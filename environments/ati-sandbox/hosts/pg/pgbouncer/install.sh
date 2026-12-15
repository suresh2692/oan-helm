#!/bin/sh
# PgBouncer on a PostgreSQL VM (PGBOUNCER.md). Runs ON the VM as root: apply.sh sends it together with the other files
# of this folder and the role check (hosts/pg/pg-role-check.py, .service). The same files go to every PostgreSQL VM.
# Idempotent: run it again after changing any of them.
#
#   sh install.sh <dir> install       PgBouncer 1.22 + its configuration + the role check; ufw 6432 from `clients`
#   sh install.sh <dir> status        package, services, listening ports, role check, pools (changes nothing)
#   sh install.sh <dir> close-direct  PostgreSQL :5432 stops accepting the `clients` (their pg_hba lines are commented
#                                     out, their ufw 5432 rules removed): from then on everything goes through PgBouncer
#   sh install.sh <dir> open-direct   undoes close-direct
#
# A configuration change is applied with a reload (no connection is dropped), unless a setting PgBouncer reads only
# at start changed (it says which: SHOW CONFIG; plus the sign-in settings and the systemd drop-in): then PgBouncer
# restarts, and its clients (HAProxy's connections) reconnect. RESTART=1 forces a restart. Nothing secret is printed.
set -eu
d=$1 action=${2:-install}
PGB_VERSION=1.22.0-1build4
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
cd "$d"
host=$(hostname)
fail() { echo "ERROR ($host): $*" >&2; exit 1; }
pg() { runuser -u postgres -- psql -XAtq -d postgres "$@"; }   # PostgreSQL on this VM: local socket, peer
admin() { runuser -u postgres -- psql -h /var/run/postgresql -p 6432 -U pgbouncer_admin -X "$@" pgbouncer; }

clients=$(sed 's/#.*//' clients | tr -s ' \t' '\n\n' | grep -v '^$' || true)
[ -n "$clients" ] || fail "clients: no addresses"
for c in $clients; do
  echo "$c" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$' || fail "clients: not an IPv4 address or range: $c"
done
# An address is one host (/32); a range (a.b.c.d/nn) is kept as it is.
cidr() { case $1 in */*) echo "$1" ;; *) echo "$1/32" ;; esac; }
ufw_on() { command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active'; }
# Number of the first ufw rule "ALLOW IN" for <port>/tcp (or <port>) from <address>, if any.
ufw_rule() {
  ufw status numbered | awk -v p="$1" -v c="$2" '/^\[/ {
    n = $0; sub(/^\[ */, "", n); sub(/\].*/, "", n)
    r = $0; sub(/^\[[^]]*\] */, "", r); split(r, f, /[ \t]+/)
    if ((f[1] == p "/tcp" || f[1] == p) && f[2] == "ALLOW" && f[3] == "IN" && f[4] == c) { print n; exit }
  }'
}

status() {
  echo "== $host"
  dpkg-query -W -f='   package: ${Package} ${Version} (${db:Status-Abbrev})\n' pgbouncer 2>/dev/null || echo "   package: pgbouncer not installed"
  echo "   held: $(apt-mark showhold | grep -cx pgbouncer || true)"
  echo "   services: pgbouncer $(systemctl is-enabled pgbouncer 2>/dev/null || true)/$(systemctl is-active pgbouncer 2>/dev/null || true), pg-role-check $(systemctl is-active pg-role-check 2>/dev/null || true)"
  ss -Hltn '( sport = :5432 or sport = :6432 or sport = :8008 )' | awk '{print "   listening: " $4}' | sort -u
  python3 -I - <<'PY'
import urllib.request, urllib.error
for path in ("/primary", "/replica"):
    try:
        r = urllib.request.urlopen("http://127.0.0.1:8008" + path, timeout=3); code, body = r.status, r.read()
    except urllib.error.HTTPError as e:
        code, body = e.code, e.read()
    except Exception as e:
        code, body = "-", str(e).encode()
    print(f"   role check {path}: {code} {body.decode().strip()}")
PY
  if ufw_on; then
    for p in 5432 6432; do
      n=0; for c in $clients; do [ -z "$(ufw_rule $p "$c")" ] || n=$((n + 1)); done
      echo "   ufw $p from clients: $n of $(echo $clients | wc -w)"
    done
  else
    echo "   ufw: not active"
  fi
  echo "   pg_hba lines for clients: $(pg -c "select count(*) from pg_hba_file_rules where type = 'host' and database = '{all}' and address::inet <<= any(string_to_array('$(echo $clients)', ' ')::inet[])") open, $(grep -c '^#direct-closed# ' "$(pg -c 'show hba_file')" || true) closed by close-direct"
  echo "   PostgreSQL client connections now, by database and user: through PgBouncer (127.0.0.1) / straight from the network / local socket"
  pg -F ' ' -c "select coalesce(datname, '-'), coalesce(usename, '-'),
      count(*) filter (where client_addr = '127.0.0.1'), count(*) filter (where client_addr <> '127.0.0.1'), count(*) filter (where client_addr is null)
    from pg_stat_activity where backend_type = 'client backend' and pid <> pg_backend_pid() group by 1, 2 order by count(*) desc, 1, 2" \
    | awk '{printf "     %-32s %-28s %4s / %4s / %4s\n", $1, $2, $3, $4, $5}'
  if systemctl is-active -q pgbouncer; then
    pools=$(admin -c 'show pools' 2>/dev/null || true)
    if [ -n "$pools" ]; then echo "$pools" | sed 's/^/   /'
    else echo "   pools: the admin console does not answer (PgBouncer not set up by install.sh yet)"; fi
  fi
}

install_pgbouncer() {
  echo "== $host: install"
  # 1. Package, pinned and held (an upgrade is a planned change: PGBOUNCER.md).
  if [ "$(dpkg-query -W -f='${Status}' pgbouncer 2>/dev/null || true)" != "hold ok installed" ] &&
     [ "$(dpkg-query -W -f='${Status}' pgbouncer 2>/dev/null || true)" != "install ok installed" ]; then
    echo "-- apt: pgbouncer $PGB_VERSION"
    log=$(mktemp)
    if ! { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o Dpkg::Options::=--force-confold "pgbouncer=$PGB_VERSION"; } >"$log" 2>&1; then
      sed 's/^/   /' "$log"; rm -f "$log"; fail "apt could not install pgbouncer $PGB_VERSION"
    fi
    rm -f "$log"
  fi
  v=$(dpkg-query -W -f='${Version}' pgbouncer)
  [ "$v" = "$PGB_VERSION" ] || fail "pgbouncer $v is installed; these files are for $PGB_VERSION (PGBOUNCER.md, upgrading)"
  apt-mark hold pgbouncer >/dev/null

  # 2. What PgBouncer relies on in PostgreSQL.
  # 2a. Its lookups: role pgbouncer_local, no password, may sign in only over the local socket as the OS user postgres
  #     (pg_hba peer + pg_ident map) and may only call pgbouncer.local_lookup(), which returns one login role's stored
  #     SCRAM secret. A role, not postgres: PgBouncer's auth_user cannot sign in as a client itself.
  hba=$(pg -c 'show hba_file'); ident=$(pg -c 'show ident_file'); conf=0
  if ! grep -Eq '^pgbouncer_local[[:space:]]+postgres[[:space:]]+pgbouncer_local([[:space:]]|$)' "$ident"; then
    printf '\n# PgBouncer on this VM: OS user postgres may sign in as pgbouncer_local (hosts/pg/pgbouncer, PGBOUNCER.md)\npgbouncer_local  postgres  pgbouncer_local\n' >> "$ident"
    conf=1
  fi
  if ! grep -Eq '^local[[:space:]]+postgres[[:space:]]+pgbouncer_local[[:space:]]+peer[[:space:]]+map=pgbouncer_local' "$hba"; then
    bak="$hba.bak-$(date +%Y%m%d-%H%M%S)"; cp -p "$hba" "$bak"
    # first in the file, before Ubuntu's `local all all peer` (which would match first and refuse)
    { printf '# PgBouncer on this VM looks users up as pgbouncer_local (hosts/pg/pgbouncer, PGBOUNCER.md). Keep it first.\n'
      printf 'local   postgres        pgbouncer_local                         peer map=pgbouncer_local\n'
      cat "$bak"; } > "$hba"
    echo "-- pg_hba.conf: lookup line added (previous: $bak)"
    conf=1
  fi
  if [ "$(pg -c 'select (select count(*) from pg_hba_file_rules where error is not null) + (select count(*) from pg_ident_file_mappings where error is not null)')" != 0 ]; then
    [ -z "${bak:-}" ] || cp -p "$bak" "$hba"
    fail "pg_hba.conf / pg_ident.conf would have errors (pg_hba restored); PgBouncer not changed"
  fi
  [ $conf = 0 ] || pg -c 'select pg_reload_conf()' >/dev/null
  if [ "$(pg -c 'select pg_is_in_recovery()')" = f ]; then
    pg -v ON_ERROR_STOP=1 <<'SQL'
SET client_min_messages = warning;
BEGIN;
DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'pgbouncer_local') THEN CREATE ROLE pgbouncer_local LOGIN; END IF;
END $$;
ALTER ROLE pgbouncer_local WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD NULL;
COMMENT ON ROLE pgbouncer_local IS 'PgBouncer on this VM: sign-in lookups only, over the local socket (no password). hosts/pg/pgbouncer/install.sh';
CREATE SCHEMA IF NOT EXISTS pgbouncer AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA pgbouncer FROM PUBLIC;
GRANT USAGE ON SCHEMA pgbouncer TO pgbouncer_local;
CREATE OR REPLACE FUNCTION pgbouncer.local_lookup(p_usename name) RETURNS TABLE(usename name, passwd text)
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS
  $f$ SELECT s.usename, s.passwd FROM pg_catalog.pg_shadow s WHERE s.usename = p_usename $f$;
REVOKE ALL ON FUNCTION pgbouncer.local_lookup(name) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION pgbouncer.local_lookup(name) TO pgbouncer_local;
COMMIT;
SQL
  fi
  # the replica gets the role and function from its primary
  runuser -u postgres -- psql -h /var/run/postgresql -U pgbouncer_local -d postgres -XAtq \
    -c "select count(*) from pgbouncer.local_lookup('postgres')" 2>/dev/null | grep -qx 1 \
    || fail "the lookup (role pgbouncer_local, function pgbouncer.local_lookup) does not work here$( [ "$(pg -c 'select pg_is_in_recovery()')" = t ] && echo ': run install on the primary first')"
  echo "-- lookups: pgbouncer_local over the local socket works"

  [ "$(pg -c "select count(*) from pg_hba_file_rules where type = 'host' and address = '127.0.0.1' and auth_method = 'scram-sha-256' and 'all' = any(database) and 'all' = any(user_name)")" -ge 1 ] \
    || fail "pg_hba.conf has no 'host all all 127.0.0.1/32 scram-sha-256' line (Ubuntu's default): PgBouncer signs clients in there"
  md5=$(pg -c "select string_agg(rolname, ' ') from pg_authid where rolcanlogin and rolpassword like 'md5%'")
  [ -z "$md5" ] || echo "   WARNING: roles with an MD5 password cannot sign in through PgBouncer until the password is set again (SCRAM): $md5"
  runuser -u postgres -- test -r "$(sed -n 's/^client_tls_key_file = //p' pgbouncer.ini)" || fail "postgres cannot read the TLS key named in pgbouncer.ini"

  # 3. The new files, next to the live ones; $t: a scratch folder for the trial run. Only the files named here are
  #    ever removed.
  new=$(mktemp -d /etc/pgbouncer/.new.XXXXXX); t=$(mktemp -d)
  cleanup() {
    rm -f "$new/pgbouncer.ini" "$new/pgbouncer_hba.conf" "$new/userlist.txt" \
          "$t/pgbouncer.ini" "$t/pgbouncer.log" "$t/pgbouncer.pid" "$t/.s.PGSQL.16432" "$t/.s.PGSQL.16432.lock"
    rmdir "$new" "$t" 2>/dev/null || true
  }
  trap cleanup EXIT
  chgrp postgres "$new"; chmod 0750 "$new"
  cp pgbouncer.ini "$new/pgbouncer.ini"
  { cat pgbouncer_hba.conf
    for c in $clients; do printf 'host    all                    all              %-16s scram-sha-256\n' "$(cidr "$c")"; done
  } > "$new/pgbouncer_hba.conf"
  # Only the admin console's user (trust, local socket only). Everyone else is looked up in PostgreSQL (auth_query).
  printf '"pgbouncer_admin" ""\n' > "$new/userlist.txt"
  chown root:postgres "$new"/*; chmod 0640 "$new"/*

  # 4. Prove the new configuration starts: a throwaway PgBouncer on 127.0.0.1:16432 with it, then stopped.
  chown postgres:postgres "$t"; chmod 0700 "$t"
  sed -e "s|^listen_addr = .*|listen_addr = 127.0.0.1|" -e "s|^listen_port = .*|listen_port = 16432|" \
      -e "s|^unix_socket_dir = .*|unix_socket_dir = $t|" -e "s|^pidfile = .*|pidfile = $t/pgbouncer.pid|" \
      -e "s|^logfile = .*|logfile = $t/pgbouncer.log|" -e "s|^auth_hba_file = .*|auth_hba_file = $new/pgbouncer_hba.conf|" \
      -e "s|^auth_file = .*|auth_file = $new/userlist.txt|" "$new/pgbouncer.ini" > "$t/pgbouncer.ini"
  chown postgres "$t/pgbouncer.ini"
  if ! runuser -u postgres -- sh -c "ulimit -n 8192; exec pgbouncer -d -q '$t/pgbouncer.ini'"; then
    sed 's/^/   /' "$t/pgbouncer.log" 2>/dev/null; fail "the new pgbouncer.ini does not start (log above); nothing changed"
  fi
  i=0; while [ ! -s "$t/pgbouncer.pid" ] && [ $i -lt 20 ]; do sleep 0.2; i=$((i + 1)); done
  pid=$(cat "$t/pgbouncer.pid" 2>/dev/null || true)
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  if grep -qE 'WARNING|ERROR|FATAL' "$t/pgbouncer.log" 2>/dev/null; then
    grep -E 'WARNING|ERROR|FATAL' "$t/pgbouncer.log" | sed 's/^/   /'
    fail "the new pgbouncer.ini starts with warnings (above); nothing changed"
  fi
  echo "-- the new configuration starts cleanly"

  # 5. Swap the files in (each rename is atomic) and reload or restart.
  restart=${RESTART:-0}
  key() { sed -n "s/^$1 = //p" "$2" 2>/dev/null; }
  # Settings a reload does not apply: the ones the running PgBouncer itself reports as not changeable (SHOW CONFIG),
  # plus who signs in how (a reload never forgets a user it already knows).
  fixed="auth_type auth_user auth_dbname auth_query auth_file"
  if systemctl is-active -q pgbouncer && admin -Atqc 'show version' >/dev/null 2>&1; then
    fixed="$fixed $(admin -Atq -F '|' -c 'show config' | awk -F '|' '$4 == "no" {print $1}')"
  else
    restart=1
  fi
  for k in $fixed; do
    if [ "$(key "$k" "$new/pgbouncer.ini")" != "$(key "$k" /etc/pgbouncer/pgbouncer.ini)" ]; then
      echo "-- $k changed: needs a restart"; restart=1
    fi
  done
  cmp -s "$new/userlist.txt" /etc/pgbouncer/userlist.txt || restart=1
  install -d -m 0755 /etc/systemd/system/pgbouncer.service.d
  if ! cmp -s pgbouncer.service.conf /etc/systemd/system/pgbouncer.service.d/openg2p.conf; then
    install -m 0644 pgbouncer.service.conf /etc/systemd/system/pgbouncer.service.d/openg2p.conf
    systemctl daemon-reload; restart=1
  fi
  mv -f "$new/pgbouncer.ini" "$new/pgbouncer_hba.conf" "$new/userlist.txt" /etc/pgbouncer/
  systemctl enable -q pgbouncer
  if [ "$restart" = 1 ] || ! systemctl is-active -q pgbouncer; then
    echo "-- restart pgbouncer"; systemctl restart pgbouncer
  else
    echo "-- reload pgbouncer"; systemctl reload pgbouncer
  fi
  i=0; until admin -Atqc 'show version' >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -lt 25 ] || fail "PgBouncer does not answer on its admin console"; sleep 0.2
  done

  # 6. Role check: also answers 503 while PgBouncer is down (POOLER_PORT), so HAProxy skips the VM. Installed after
  #    PgBouncer is up, so the VM never looks down because of this step.
  rc=0
  cmp -s pg-role-check.py /usr/local/bin/pg-role-check || { install -m 0755 pg-role-check.py /usr/local/bin/pg-role-check; rc=1; }
  cmp -s pg-role-check.service /etc/systemd/system/pg-role-check.service || { install -m 0644 pg-role-check.service /etc/systemd/system/pg-role-check.service; rc=1; }
  if [ $rc = 1 ]; then echo "-- restart pg-role-check"; systemctl daemon-reload; systemctl restart pg-role-check; fi

  # 7. Firewall: 6432 from the clients only.
  if ufw_on; then
    for c in $clients; do
      [ -n "$(ufw_rule 6432 "$c")" ] || ufw allow proto tcp from "$c" to any port 6432 comment 'PgBouncer, k8s worker' >/dev/null
    done
  else
    echo "   WARNING: ufw is not active: 6432 is open to anything that reaches this VM"
  fi

  # 8. A sign-in through PgBouncer (TLS, SCRAM pass-through) as postgres, where this VM keeps its password.
  if [ -s /root/.openg2p/postgres-password ]; then
    p=$(mktemp); chmod 0600 "$p"
    printf '127.0.0.1:6432:*:postgres:%s\n' "$(sed 's/[\\:]/\\&/g' /root/.openg2p/postgres-password)" > "$p"
    PGPASSFILE=$p psql "host=127.0.0.1 port=6432 dbname=postgres user=postgres sslmode=require connect_timeout=5" -XAtq \
      -c "select '-- sign-in through PgBouncer (TLS, SCRAM): ' || current_user || ' on ' || current_setting('cluster_name') || ', PostgreSQL sees the client at ' || host(inet_client_addr())" \
      || { rm -f "$p"; fail "signing in through PgBouncer failed"; }
    rm -f "$p"
  else
    echo "-- no /root/.openg2p/postgres-password here: the sign-in is checked from the cluster (PGBOUNCER.md)"
  fi
  status
}

hba_change() { # close|open
  hba=$(pg -c 'show hba_file')
  bak="$hba.bak-$(date +%Y%m%d-%H%M%S)"
  cp -p "$hba" "$bak"
  for c in $clients; do
    re=$(cidr "$c" | sed 's/\./\./g')
    if [ "$1" = close ]; then
      sed -i -E "s|^(host[[:space:]]+all[[:space:]]+all[[:space:]]+$re[[:space:]].*)$|#direct-closed# |" "$hba"
    else
      sed -i -E "s|^#direct-closed# (host[[:space:]]+all[[:space:]]+all[[:space:]]+$re[[:space:]].*)$||" "$hba"
    fi
  done
  if [ "$(pg -c 'select count(*) from pg_hba_file_rules where error is not null')" != 0 ]; then
    cp -p "$bak" "$hba"; fail "pg_hba.conf would have errors; restored, nothing changed"
  fi
  if cmp -s "$hba" "$bak"; then rm -f "$bak"; echo "-- pg_hba.conf: nothing to change"
  else pg -c 'select pg_reload_conf()' >/dev/null; echo "-- pg_hba.conf changed and reloaded (previous: $bak)"; fi
}

case $action in
  install) install_pgbouncer ;;
  status) status ;;
  close-direct)
    echo "== $host: close direct access to PostgreSQL :5432 from the clients"
    systemctl is-active -q pgbouncer || fail "PgBouncer is not running: closing direct access would cut the clients off"
    hba_change close
    if ufw_on; then
      for c in $clients; do while n=$(ufw_rule 5432 "$c") && [ -n "$n" ]; do ufw --force delete "$n" >/dev/null; done; done
    fi
    status ;;
  open-direct)
    echo "== $host: open direct access to PostgreSQL :5432 from the clients again"
    hba_change open
    if ufw_on; then
      for c in $clients; do
        [ -n "$(ufw_rule 5432 "$c")" ] || ufw allow proto tcp from "$c" to any port 5432 comment 'PostgreSQL, k8s worker' >/dev/null
      done
    fi
    status ;;
  *) fail "unknown action $action (install, status, close-direct, open-direct)" ;;
esac
