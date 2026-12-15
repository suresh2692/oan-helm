"""Make or update the Garage UI's Keycloak client (garage-ui chart, GARAGE-UI.md). Idempotent: run after every
garage-ui install and upgrade by Job <name>-keycloak.

In realm REALM: the confidential client CLIENT_ID with the secret from /run/client/client-secret (the chart generates
and keeps it), the return address ROOT_URL/auth/oidc/callback and logout return ROOT_URL/login; its client role
VIEWER_ROLE; a mapper that puts the user's roles of this client into the flat claim ROLE_CLAIM (ID token, access
token, userinfo); and, if VIEWER_GROUP is set, that group holding the role. Settings of the client that are not listed
here are left as they are; the role and group are never removed.

Signs in to the master realm as ADMIN_USER with the password in /run/keycloak-admin/password (admin-cli). Prints no
secret: errors show only the HTTP status and Keycloak's error message.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

KC = os.environ["KEYCLOAK_URL"].rstrip("/")
REALM = os.environ["REALM"]
CLIENT_ID = os.environ["CLIENT_ID"]
ROOT = os.environ["ROOT_URL"].rstrip("/")
ROLE = os.environ["VIEWER_ROLE"]
GROUP = os.environ.get("VIEWER_GROUP", "")
CLAIM = os.environ["ROLE_CLAIM"]
ADMIN_USER = os.environ["ADMIN_USER"]
MAPPER_NAME = f"{CLIENT_ID} roles"


class KeycloakError(Exception):
    pass


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


def call(method, path, token=None, form=None, body=None, missing_ok=False):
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
    request = urllib.request.Request(KC + path, data=data, headers=headers, method=method)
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
            detail = err.get("errorMessage") or err.get("error") or ""
        except (ValueError, AttributeError):
            pass
        # the path carries no secret; request bodies are never printed
        raise KeycloakError(f"{method} {path.split('?')[0]}: HTTP {e.code} {detail}".strip()) from None


def admin_token():
    form = {"grant_type": "password", "client_id": "admin-cli", "username": ADMIN_USER,
            "password": read("/run/keycloak-admin/password")}
    for attempt in range(30):
        try:
            return call("POST", "/realms/master/protocol/openid-connect/token", form=form)["access_token"]
        except (KeycloakError, urllib.error.URLError, OSError) as e:
            print(f"waiting for Keycloak ({attempt + 1}/30): {e}", flush=True)
            time.sleep(10)
    raise SystemExit("Keycloak did not answer: nothing changed")


def main():
    token = admin_token()
    base = f"/admin/realms/{urllib.parse.quote(REALM)}"
    secret = read("/run/client/client-secret")

    wanted = {
        "clientId": CLIENT_ID,
        "name": "Garage UI (read-only)",
        "description": "Read-only Garage object store UI. Made by the garage-ui chart; changes here are "
                       "overwritten at its next upgrade.",
        "enabled": True,
        "protocol": "openid-connect",
        "publicClient": False,
        "bearerOnly": False,
        "clientAuthenticatorType": "client-secret",
        "secret": secret,
        "standardFlowEnabled": True,
        "implicitFlowEnabled": False,
        "directAccessGrantsEnabled": False,
        "serviceAccountsEnabled": False,
        "rootUrl": ROOT,
        "baseUrl": "/",
        "redirectUris": [f"{ROOT}/auth/oidc/callback"],
        "webOrigins": [ROOT],
    }
    found = call("GET", f"{base}/clients?clientId={urllib.parse.quote(CLIENT_ID)}", token)
    if found:
        client = found[0]
        client.update(wanted)
        client.setdefault("attributes", {})["post.logout.redirect.uris"] = f"{ROOT}/login"
        call("PUT", f"{base}/clients/{client['id']}", token, body=client)
        cid = client["id"]
        print(f"client {CLIENT_ID}: updated")
    else:
        wanted["attributes"] = {"post.logout.redirect.uris": f"{ROOT}/login"}
        call("POST", f"{base}/clients", token, body=wanted)
        cid = call("GET", f"{base}/clients?clientId={urllib.parse.quote(CLIENT_ID)}", token)[0]["id"]
        print(f"client {CLIENT_ID}: created")
    stored = call("GET", f"{base}/clients/{cid}/client-secret", token) or {}
    if stored.get("value") != secret:
        raise SystemExit(f"client {CLIENT_ID}: Keycloak holds a different secret than Secret oidc-client-secret")
    print(f"client {CLIENT_ID}: secret matches the chart's; return address {ROOT}/auth/oidc/callback")

    role = call("GET", f"{base}/clients/{cid}/roles/{urllib.parse.quote(ROLE)}", token, missing_ok=True)
    if role is None:
        call("POST", f"{base}/clients/{cid}/roles", token,
             body={"name": ROLE, "description": "May list and read the Garage buckets in the Garage UI"})
        role = call("GET", f"{base}/clients/{cid}/roles/{urllib.parse.quote(ROLE)}", token)
        print(f"role {CLIENT_ID}/{ROLE}: created")
    else:
        print(f"role {CLIENT_ID}/{ROLE}: exists")

    mapper = {
        "name": MAPPER_NAME,
        "protocol": "openid-connect",
        "protocolMapper": "oidc-usermodel-client-role-mapper",
        "config": {
            "usermodel.clientRoleMapping.clientId": CLIENT_ID,
            "claim.name": CLAIM,
            "multivalued": "true",
            "jsonType.label": "String",
            "id.token.claim": "true",
            "access.token.claim": "true",
            "userinfo.token.claim": "true",
            "introspection.token.claim": "true",
        },
    }
    mappers = call("GET", f"{base}/clients/{cid}/protocol-mappers/models", token) or []
    current = next((m for m in mappers if m.get("name") == MAPPER_NAME), None)
    if current is None:
        call("POST", f"{base}/clients/{cid}/protocol-mappers/models", token, body=mapper)
        print(f"mapper '{MAPPER_NAME}' -> claim {CLAIM}: created")
    else:
        mapper["id"] = current["id"]
        call("PUT", f"{base}/clients/{cid}/protocol-mappers/models/{current['id']}", token, body=mapper)
        print(f"mapper '{MAPPER_NAME}' -> claim {CLAIM}: updated")

    if GROUP:
        groups = call("GET", f"{base}/groups?search={urllib.parse.quote(GROUP)}&briefRepresentation=true", token) or []
        group = next((g for g in groups if g.get("name") == GROUP), None)
        if group is None:
            call("POST", f"{base}/groups", token, body={"name": GROUP})
            groups = call("GET", f"{base}/groups?search={urllib.parse.quote(GROUP)}&briefRepresentation=true", token)
            group = next(g for g in groups if g.get("name") == GROUP)
            print(f"group {GROUP}: created")
        else:
            print(f"group {GROUP}: exists")
        held = call("GET", f"{base}/groups/{group['id']}/role-mappings/clients/{cid}", token) or []
        if not any(r.get("name") == ROLE for r in held):
            call("POST", f"{base}/groups/{group['id']}/role-mappings/clients/{cid}", token,
                 body=[{"id": role["id"], "name": role["name"]}])
            print(f"group {GROUP}: given role {CLIENT_ID}/{ROLE}")
        else:
            print(f"group {GROUP}: holds role {CLIENT_ID}/{ROLE}")
    print("done")


if __name__ == "__main__":
    try:
        main()
    except KeycloakError as e:
        sys.exit(f"Keycloak: {e}")
