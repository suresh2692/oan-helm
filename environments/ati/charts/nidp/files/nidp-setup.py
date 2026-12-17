"""NIDP integration setup on ATI (nidp chart, NIDP.md). Run before every install and upgrade by Job <secretName>-setup,
in the service's own image (it has asyncpg and cryptography). Idempotent.

1. service-db: the login SERVICE_DB_USER (password /run/setup/service-db-password) and the database SERVICE_DB_NAME
   owned by it, as SERVICE_DB_ADMIN_USER (/run/admin/service-db/password), through SERVICE_DB_HOST. PgBouncer looks
   passwords up when someone signs in, so a new login works at once. The service makes its own tables at start.
Only when GEN2_ACCOUNTS is "true" (values gen2.accounts):
2. Registry database REGISTRY_DB_NAME: the login REGISTRY_DB_USER (/run/setup/registry-db-password) with SELECT on
   the three tables the Gen 2 retries read, UPDATE on the Fayda columns of g2p_intake_form_farmers they write and on
   g2p_intake_form_submissions.last_updated_at (the service locks the submission row FOR UPDATE, which needs an UPDATE
   grant on one column), as REGISTRY_DB_ADMIN_USER (/run/admin/registry-db/password) on REGISTRY_DB_HOST (the
   primary). Stops if a table is missing (a farmer registry without the intake forms).
3. Partner Management (PM_URL): the partner PARTNER_ID with the public half of /run/setup/partner-key.pem as key
   PARTNER_KID (RS256), approved; any other active key of the partner is revoked in the same request. Signs in to
   Keycloak realm KEYCLOAK_REALM as PM_CLIENT_ID (/run/admin/pm/client-secret).

Prints no secret. Passwords reach PostgreSQL only as SCRAM verifiers computed here, so no server log can hold one;
errors show the step, the HTTP status and the server's message, never a request body.
"""
import asyncio
import base64
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import asyncpg
from cryptography.hazmat.primitives import serialization

E = os.environ

# g2p_intake_form_farmers columns the service writes (gen2/pending_writer.py, plus birth_date_ec and estimated_age it
# clears); only those the table has are granted.
FAYDA_COLUMNS = (
    "first_name", "middle_name", "last_name", "first_name_amharic", "father_name_amharic", "grandfather_name_amharic",
    "first_name_local", "middle_name_local", "last_name_local", "local_name_from_fayda", "gender", "birth_date",
    "foundational_id", "fin", "has_national_id", "fayda_validated", "fayda_response", "foundational_id_status",
    "foundational_id_description", "foundational_id_expiry_date", "fin_status", "fin_description", "rid_status",
    "rid_description", "enrichment_status", "enrichment_remark", "birth_date_ec", "estimated_age",
)
READ_TABLES = ("g2p_intake_form_submissions", "g2p_intake_form_farmers", "g2p_register_farmers")


class StepError(Exception):
    pass


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


def ident(name):
    return '"' + name.replace('"', '""') + '"'


def literal(text):
    return "'" + text.replace("'", "''") + "'"


# --- PostgreSQL ---------------------------------------------------------------------------------------------------

def scram_verifier(password, salt=None, iterations=4096):
    """PostgreSQL's SCRAM-SHA-256 verifier for a password (RFC 7677), as pg_authid.rolpassword stores it."""
    salt = salt if salt is not None else os.urandom(16)
    salted = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
    client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
    stored_key = hashlib.sha256(client_key).digest()
    server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
    b64 = lambda b: base64.b64encode(b).decode()  # noqa: E731
    return f"SCRAM-SHA-256${iterations}:{b64(salt)}${b64(stored_key)}:{b64(server_key)}"


def verifier_matches(stored, password):
    try:
        method, rest = stored.split("$", 1)
        params, _keys = rest.split("$", 1)
        iterations, salt = params.split(":", 1)
        if method != "SCRAM-SHA-256":
            return False
        return hmac.compare_digest(stored, scram_verifier(password, base64.b64decode(salt), int(iterations)))
    except (ValueError, TypeError):
        return False


async def connect(host, port, dbname, user, password):
    where = f"{user}@{host}:{port}/{dbname}"
    for attempt in range(1, 31):
        try:
            # statement_cache_size=0: PgBouncer may pool in transaction mode (the registry database does)
            return await asyncpg.connect(host=host, port=int(port), database=dbname, user=user, password=password,
                                         timeout=10, statement_cache_size=0,
                                         server_settings={"application_name": "nidp-setup"})
        except (asyncpg.InvalidPasswordError, asyncpg.InvalidAuthorizationSpecificationError) as e:
            # asyncpg's messages never contain the password
            raise StepError(f"{where}: {e}") from None
        except (OSError, asyncio.TimeoutError, asyncpg.PostgresError, asyncpg.InterfaceError) as e:
            msg = (str(e).strip().splitlines() or [type(e).__name__])[0]
            print(f"waiting for {where} ({attempt}/30): {msg}", flush=True)
            time.sleep(10)
    raise StepError(f"{where} did not answer")


async def ensure_login(conn, role, password):
    """Make the login role, or set its password when the stored one differs. Returns what it did."""
    try:
        row = await conn.fetchrow("SELECT rolpassword FROM pg_authid WHERE rolname = $1", role)
        exists, stored = row is not None, (row[0] if row else None)
    except asyncpg.InsufficientPrivilegeError:
        exists, stored = await conn.fetchval("SELECT 1 FROM pg_roles WHERE rolname = $1", role) is not None, None
    if not exists:
        await conn.execute(f"CREATE ROLE {ident(role)} LOGIN PASSWORD {literal(scram_verifier(password))}")
        return "created"
    if stored and verifier_matches(stored, password):
        await conn.execute(f"ALTER ROLE {ident(role)} LOGIN")
        return "exists, password unchanged"
    await conn.execute(f"ALTER ROLE {ident(role)} LOGIN PASSWORD {literal(scram_verifier(password))}")
    return "exists, password set"


async def service_db():
    user, db, host, port = E["SERVICE_DB_USER"], E["SERVICE_DB_NAME"], E["SERVICE_DB_HOST"], E["SERVICE_DB_PORT"]
    password = read("/run/setup/service-db-password")
    conn = await connect(host, port, "postgres", E["SERVICE_DB_ADMIN_USER"], read("/run/admin/service-db/password"))
    try:
        print(f"service-db: login {user}: {await ensure_login(conn, user, password)}")
        owner = await conn.fetchval("SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = $1", db)
        if owner is None:
            await conn.execute(f"CREATE DATABASE {ident(db)} OWNER {ident(user)}")
            print(f"service-db: database {db}: created, owner {user}")
        elif owner != user:
            await conn.execute(f"ALTER DATABASE {ident(db)} OWNER TO {ident(user)}")
            print(f"service-db: database {db}: owner {owner} -> {user}")
        else:
            print(f"service-db: database {db}: exists, owner {user}")
        await conn.execute(f"REVOKE ALL ON DATABASE {ident(db)} FROM PUBLIC")
    finally:
        await conn.close()
    # the service's own sign-in, as it will do it
    check = await connect(host, port, db, user, password)
    await check.close()
    print(f"service-db: {user} signs in to {db}")


async def registry_db():
    user, db = E["REGISTRY_DB_USER"], E["REGISTRY_DB_NAME"]
    conn = await connect(E["REGISTRY_DB_HOST"], E["REGISTRY_DB_PORT"], db, E["REGISTRY_DB_ADMIN_USER"],
                         read("/run/admin/registry-db/password"))
    try:
        missing = [t for t in READ_TABLES if await conn.fetchval("SELECT to_regclass($1)", f"public.{t}") is None]
        if missing:
            raise StepError(f"registry database {db} has no table {', '.join(missing)}: not a Gen 2 farmer registry")
        print(f"registry: login {user}: {await ensure_login(conn, user, read('/run/setup/registry-db-password'))}")
        u = ident(user)
        await conn.execute(f"ALTER ROLE {u} NOSUPERUSER NOCREATEDB NOCREATEROLE")
        await conn.execute(f"GRANT CONNECT ON DATABASE {ident(db)} TO {u}")
        await conn.execute(f"GRANT USAGE ON SCHEMA public TO {u}")
        await conn.execute(f"GRANT SELECT ON {', '.join('public.' + ident(t) for t in READ_TABLES)} TO {u}")
        await conn.execute(f"GRANT UPDATE (last_updated_at) ON public.g2p_intake_form_submissions TO {u}")
        present = [r[0] for r in await conn.fetch(
            "SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' "
            "AND table_name = 'g2p_intake_form_farmers' AND column_name = ANY($1::text[]) ORDER BY column_name",
            list(FAYDA_COLUMNS))]
        if not present:
            raise StepError(f"registry database {db}: g2p_intake_form_farmers has none of the Fayda columns")
        await conn.execute(f"GRANT UPDATE ({', '.join(ident(c) for c in present)}) "
                           f"ON public.g2p_intake_form_farmers TO {u}")
        print(f"registry: {user} may read {', '.join(READ_TABLES)}; may update {len(present)} Fayda columns of "
              "g2p_intake_form_farmers and g2p_intake_form_submissions.last_updated_at")
    finally:
        await conn.close()


# --- HTTP (Keycloak, Partner Management) --------------------------------------------------------------------------

def call(base, method, path, token=None, form=None, body=None, missing_ok=False, what=""):
    headers = {"Accept": "application/json"}
    data = None
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    elif body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(base.rstrip("/") + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        if missing_ok and e.code == 404:
            return None
        detail = ""
        try:
            err = json.loads(e.read() or b"{}")
            detail = err.get("errorMessage") or err.get("error_description") or err.get("error") or err.get("detail") or ""
            if not isinstance(detail, str):
                detail = json.dumps(detail)[:300]
        except (ValueError, AttributeError):
            pass
        # the path carries no secret; request bodies are never printed
        raise StepError(f"{what}{method} {path.split('?')[0]}: HTTP {e.code} {detail}".strip()) from None


def token(realm, form, what):
    """An access token from Keycloak's realm `realm` (KEYCLOAK_URL), waiting for Keycloak to answer."""
    path = f"/realms/{urllib.parse.quote(realm)}/protocol/openid-connect/token"
    for attempt in range(1, 31):
        try:
            return call(E["KEYCLOAK_URL"], "POST", path, form=form, what=what)["access_token"]
        except (urllib.error.URLError, OSError) as e:
            print(f"waiting for Keycloak ({attempt}/30): {e}", flush=True)
            time.sleep(10)
    raise StepError(f"{what}Keycloak did not answer")


def same_key(a, b):
    norm = lambda pem: "".join(pem.split())  # noqa: E731
    return norm(a) == norm(b)


def partner():
    pid, kid = E["PARTNER_ID"], E["PARTNER_KID"]
    private = serialization.load_pem_private_key(read("/run/setup/partner-key.pem").encode(), password=None)
    public = private.public_key().public_bytes(serialization.Encoding.PEM,
                                               serialization.PublicFormat.SubjectPublicKeyInfo).decode()
    t = token(E["KEYCLOAK_REALM"], {"grant_type": "client_credentials", "client_id": E["PM_CLIENT_ID"],
                                    "client_secret": read("/run/admin/pm/client-secret")},
              "Partner Management sign-in: ")
    pm = lambda *a, **k: call(E["PM_URL"], *a, token=t, what="Partner Management: ", **k)  # noqa: E731

    known = pm("GET", f"/partners/{urllib.parse.quote(pid)}", missing_ok=True) is not None
    keys = pm("GET", f"/partners/{urllib.parse.quote(pid)}/keys") if known else []
    keys = keys if isinstance(keys, list) else (keys or {}).get("keys", [])
    active = [k for k in keys if str(k.get("status", "")).lower() == "active"]
    mine = next((k for k in active if k.get("kid") == kid), None)
    if mine is not None:
        if mine.get("public_key") and not same_key(mine["public_key"], public):
            raise StepError(f"Partner Management: key {kid} of {pid} is active with a different public key")
        print(f"partner management: {pid}: key {kid} active")
        return
    body = {"partner_id": pid,
            "description": "oan-nidp-integration on ATI (nidp chart): signs NIDP (Fayda) updates",
            "keys": [{"kid": kid, "algorithm": "RS256", "public_key": public}]}
    if known:
        revoke = [k["kid"] for k in active if k.get("kid")]
        if revoke:
            body["revoke_kids"] = revoke
        made = pm("POST", "/partners/requests/key-update", body=body)
        what = f"key {kid} added" + (f", {', '.join(revoke)} revoked" if revoke else "")
    else:
        body.update(name=E["PARTNER_NAME"], org_name=E["PARTNER_ORG"])
        made = pm("POST", "/partners/requests/onboarding", body=body)
        what = f"onboarded with key {kid}"
    pm("POST", f"/partners/requests/{made['id']}/approve", body={"notes": "nidp chart (ATI)"})
    keys = pm("GET", f"/partners/{urllib.parse.quote(pid)}/keys")
    keys = keys if isinstance(keys, list) else (keys or {}).get("keys", [])
    if not any(k.get("kid") == kid and str(k.get("status", "")).lower() == "active" for k in keys):
        raise StepError(f"Partner Management: request approved but key {kid} of {pid} is not active")
    print(f"partner management: {pid}: {what}, approved")


async def main():
    await service_db()
    if E.get("GEN2_ACCOUNTS") == "true":
        await registry_db()
        partner()
    else:
        print("gen2.accounts off: no registry login or partner (as on QA)")
    print("done")


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except StepError as e:
        sys.exit(str(e))
