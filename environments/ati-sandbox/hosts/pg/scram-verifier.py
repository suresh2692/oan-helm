#!/usr/bin/env python3
"""Print `ALTER ROLE <role> ... PASSWORD '<SCRAM-SHA-256 verifier>'` for a password read from a file.

The plaintext password never reaches PostgreSQL, its logs or a process argument list: only the verifier (the same
string PostgreSQL itself stores in pg_authid) goes into the SQL. Run as root on the host that keeps the password file.

Usage: python3 -I scram-verifier.py <role> <password-file> [extra role options, e.g. "LOGIN REPLICATION"]
  The role is created if it doesn't exist, else altered.
"""
import base64
import hashlib
import hmac
import os
import sys

role, pwfile = sys.argv[1], sys.argv[2]
opts = sys.argv[3] if len(sys.argv) > 3 else "LOGIN"
password = open(pwfile, encoding="utf-8").read().strip().encode()
salt = os.urandom(16)
iterations = 4096
salted = hashlib.pbkdf2_hmac("sha256", password, salt, iterations)
client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
stored_key = hashlib.sha256(client_key).digest()
server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
b64 = lambda b: base64.b64encode(b).decode()
verifier = f"SCRAM-SHA-256${iterations}:{b64(salt)}${b64(stored_key)}:{b64(server_key)}"
ident = '"' + role.replace('"', '""') + '"'
print(f"""DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '{role}') THEN CREATE ROLE {ident}; END IF;
END $$;
ALTER ROLE {ident} WITH {opts} PASSWORD '{verifier}';""")
