"""Land API setup on ATI (land-api chart, LAND-API.md). Run before every install and upgrade by Job
<secretName>-setup, in the service's own image (it has psycopg2 and cryptography). Idempotent.

1. service-db: the login LAND_SVC_CONTROL_PGUSER (password /run/setup/control-password) and the database
   LAND_SVC_CONTROL_PGDATABASE owned by it, as CONTROL_ADMIN_USER (/run/admin/control-db/password), through
   LAND_SVC_CONTROL_PGHOST. PgBouncer looks passwords up when someone signs in, so a new login works at once.
2. Registry database LAND_SVC_ODOO_PGDATABASE: the login LAND_SVC_ODOO_PGUSER (/run/setup/reader-password), read-only,
   with SELECT on the view REGISTRY_VIEW and nothing else, as REGISTRY_ADMIN_USER (/run/admin/registry-db/password)
   on REGISTRY_ADMIN_HOST (the primary; the replica the service reads gets it by replication). Stops if the registry
   has no such view (a farmer registry without the NRLAIS land integration).
3. Keycloak realm KEYCLOAK_REALM: the confidential client LAND_SVC_KEYCLOAK_CLIENT_ID, service account only, secret
   /run/setup/client-secret; its service account holds the client role READER_ROLE of client READER_ROLE_CLIENT.
   Signs in to the master realm as KEYCLOAK_ADMIN_USER (/run/admin/keycloak/password).
4. Partner Management (PM_URL): the partner LAND_SVC_PARTNER_SENDER_ID with the public half of
   /run/setup/partner-key.pem as key LAND_SVC_PARTNER_SIGNING_KID (RS256), approved; any other active key of the
   partner is revoked in the same request. Signs in as PM_CLIENT_ID (/run/admin/pm/client-secret).

Prints no secret. Passwords reach PostgreSQL only as SCRAM verifiers computed here, so no server log can hold one;
errors show the step, the HTTP status and the server's message, never a request body.
"""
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

import psycopg2
from psycopg2 import sql
from cryptography.hazmat.primitives import serialization

E = os.environ


class StepError(Exception):
    pass


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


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
        params, keys = rest.split("$", 1)
        iterations, salt = params.split(":", 1)
        if method != "SCRAM-SHA-256":
            return False
        return hmac.compare_digest(stored, scram_verifier(password, base64.b64decode(salt), int(iterations)))
    except (ValueError, TypeError):
        return False


def connect(host, port, dbname, user, password):
    where = f"{user}@{host}:{port}/{dbname}"
    for attempt in range(1, 31):
        try:
            conn = psycopg2.connect(host=host, port=int(port), dbname=dbname, user=user, password=password,
                                    connect_timeout=10, application_name="land-api-setup")
            conn.autocommit = True
            return conn
        except psycopg2.OperationalError as e:
            # psycopg2's messages never contain the password
            msg = (str(e).strip().splitlines() or [type(e).__name__])[0]
            if "password authentication failed" in msg or "no pg_hba.conf entry" in msg:
                raise StepError(f"{where}: {msg}") from None
            print(f"waiting for {where} ({attempt}/30): {msg}", flush=True)
            time.sleep(10)
    raise StepError(f"{where} did not answer")


def ensure_login(cur, role, password):
    """Make the login role, or set its password when the stored one differs. Returns what it did."""
    ident = sql.Identifier(role)
    try:
        cur.execute("SELECT rolpassword FROM pg_authid WHERE rolname = %s", (role,))
        row = cur.fetchone()
        exists, stored = row is not None, (row[0] if row else None)
    except psycopg2.Error:
        # not allowed to read pg_authid (autocommit, so nothing to roll back): pg_roles, and always set the password
        cur.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (role,))
        exists, stored = cur.fetchone() is not None, None
    if not exists:
        cur.execute(sql.SQL("CREATE ROLE {} LOGIN PASSWORD {}").format(ident, sql.Literal(scram_verifier(password))))
        return "created"
    if stored and verifier_matches(stored, password):
        cur.execute(sql.SQL("ALTER ROLE {} LOGIN").format(ident))
        return "exists, password unchanged"
    cur.execute(sql.SQL("ALTER ROLE {} LOGIN PASSWORD {}").format(ident, sql.Literal(scram_verifier(password))))
    return "exists, password set"


def control_db():
    user, db = E["LAND_SVC_CONTROL_PGUSER"], E["LAND_SVC_CONTROL_PGDATABASE"]
    conn = connect(E["LAND_SVC_CONTROL_PGHOST"], E["LAND_SVC_CONTROL_PGPORT"], "postgres",
                   E["CONTROL_ADMIN_USER"], read("/run/admin/control-db/password"))
    try:
        with conn.cursor() as cur:
            print(f"service-db: login {user}: {ensure_login(cur, user, read('/run/setup/control-password'))}")
            cur.execute("SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = %s", (db,))
            row = cur.fetchone()
            if row is None:
                cur.execute(sql.SQL("CREATE DATABASE {} OWNER {}").format(sql.Identifier(db), sql.Identifier(user)))
                print(f"service-db: database {db}: created, owner {user}")
            elif row[0] != user:
                cur.execute(sql.SQL("ALTER DATABASE {} OWNER TO {}").format(sql.Identifier(db), sql.Identifier(user)))
                print(f"service-db: database {db}: owner {row[0]} -> {user}")
            else:
                print(f"service-db: database {db}: exists, owner {user}")
            cur.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(sql.Identifier(db)))
    finally:
        conn.close()
    # the service's own sign-in, as it will do it
    check = connect(E["LAND_SVC_CONTROL_PGHOST"], E["LAND_SVC_CONTROL_PGPORT"], db, user,
                    read("/run/setup/control-password"))
    check.close()
    print(f"service-db: {user} signs in to {db}")


def registry_db():
    user, db, view = E["LAND_SVC_ODOO_PGUSER"], E["LAND_SVC_ODOO_PGDATABASE"], E["REGISTRY_VIEW"]
    conn = connect(E["REGISTRY_ADMIN_HOST"], E["REGISTRY_ADMIN_PORT"], db,
                   E["REGISTRY_ADMIN_USER"], read("/run/admin/registry-db/password"))
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT to_regclass(%s)", (f"public.{view}",))
            if cur.fetchone()[0] is None:
                raise StepError(f"registry database {db} has no view public.{view}: the farmer registry needs the "
                                "NRLAIS land integration (LAND-API.md)")
            print(f"registry: login {user}: {ensure_login(cur, user, read('/run/setup/reader-password'))}")
            ident = sql.Identifier(user)
            cur.execute(sql.SQL("ALTER ROLE {} SET default_transaction_read_only = on").format(ident))
            cur.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO {}").format(sql.Identifier(db), ident))
            cur.execute(sql.SQL("GRANT USAGE ON SCHEMA public TO {}").format(ident))
            cur.execute(sql.SQL("GRANT SELECT ON {} TO {}").format(sql.Identifier("public", view), ident))
            print(f"registry: {user} may read public.{view} (read-only)")
    finally:
        conn.close()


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


def keycloak():
    kc, realm = E["KEYCLOAK_URL"].rstrip("/"), E["KEYCLOAK_REALM"]
    client_id, role_client, role_name = E["LAND_SVC_KEYCLOAK_CLIENT_ID"], E["READER_ROLE_CLIENT"], E["READER_ROLE"]
    secret = read("/run/setup/client-secret")
    t = token("master", {"grant_type": "password", "client_id": "admin-cli", "username": E["KEYCLOAK_ADMIN_USER"],
                         "password": read("/run/admin/keycloak/password")}, "Keycloak: ")
    base = f"/admin/realms/{urllib.parse.quote(realm)}"
    kcall = lambda *a, **k: call(kc, *a, token=t, what="Keycloak: ", **k)  # noqa: E731

    def client_uuid(cid):
        found = kcall("GET", f"{base}/clients?clientId={urllib.parse.quote(cid)}") or []
        return found[0] if found else None

    wanted = {
        "clientId": client_id,
        "name": "Land API (NRLAIS lookups)",
        "description": "oan-land-api-integration on ATI: reads change requests through the farmer registry's staff "
                       "API. Made by the land-api chart; changes here are overwritten at its next upgrade.",
        "enabled": True, "protocol": "openid-connect", "publicClient": False, "bearerOnly": False,
        "clientAuthenticatorType": "client-secret", "secret": secret,
        "standardFlowEnabled": False, "implicitFlowEnabled": False, "directAccessGrantsEnabled": False,
        "serviceAccountsEnabled": True,
    }
    client = client_uuid(client_id)
    if client:
        client.update(wanted)
        kcall("PUT", f"{base}/clients/{client['id']}", body=client)
        print(f"keycloak: client {client_id}: updated")
    else:
        kcall("POST", f"{base}/clients", body=wanted)
        client = client_uuid(client_id)
        print(f"keycloak: client {client_id}: created")
    stored = kcall("GET", f"{base}/clients/{client['id']}/client-secret") or {}
    if stored.get("value") != secret:
        raise StepError(f"Keycloak: client {client_id} holds a different secret than the chart's")
    print(f"keycloak: client {client_id}: secret matches the chart's")

    holder = client_uuid(role_client)
    if not holder:
        raise StepError(f"Keycloak: realm {realm} has no client {role_client}")
    role = kcall("GET", f"{base}/clients/{holder['id']}/roles/{urllib.parse.quote(role_name)}", missing_ok=True)
    if role is None:
        raise StepError(f"Keycloak: client {role_client} has no role '{role_name}' (keycloak.readerRole)")
    user = kcall("GET", f"{base}/clients/{client['id']}/service-account-user")
    held = kcall("GET", f"{base}/users/{user['id']}/role-mappings/clients/{holder['id']}") or []
    if any(r.get("name") == role_name for r in held):
        print(f"keycloak: service account of {client_id} holds {role_client}/'{role_name}'")
    else:
        kcall("POST", f"{base}/users/{user['id']}/role-mappings/clients/{holder['id']}",
              body=[{"id": role["id"], "name": role["name"]}])
        print(f"keycloak: service account of {client_id} given {role_client}/'{role_name}'")


def same_key(a, b):
    norm = lambda pem: "".join(pem.split())  # noqa: E731
    return norm(a) == norm(b)


def partner():
    pid, kid = E["LAND_SVC_PARTNER_SENDER_ID"], E["LAND_SVC_PARTNER_SIGNING_KID"]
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
            "description": "oan-land-api-integration on ATI (land-api chart): signs NRLAIS land updates",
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
    pm("POST", f"/partners/requests/{made['id']}/approve", body={"notes": "land-api chart (ATI)"})
    keys = pm("GET", f"/partners/{urllib.parse.quote(pid)}/keys")
    keys = keys if isinstance(keys, list) else (keys or {}).get("keys", [])
    if not any(k.get("kid") == kid and str(k.get("status", "")).lower() == "active" for k in keys):
        raise StepError(f"Partner Management: request approved but key {kid} of {pid} is not active")
    print(f"partner management: {pid}: {what}, approved")


def main():
    for step in (control_db, registry_db, keycloak, partner):
        step()
    print("done")


if __name__ == "__main__":
    try:
        main()
    except StepError as e:
        sys.exit(str(e))
