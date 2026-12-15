#!/bin/sh
# PostgreSQL 16 on an ATI database VM: one read-write server, set up the way registry-db-pri and commons-db were
# (DB-SETUP.md). Runs ON the VM as root: hosts/pg/apply.sh sends it with the server's settings and the files it needs.
# Idempotent: steps already done are skipped, so run it again after changing a settings file.
#
#   sh install.sh <dir> <server> check     what is on the VM and what `install` would do (changes nothing)
#   sh install.sh <dir> <server> install   the steps below
#
#   1 data volume  the server's disks (`servers`) -> LVM -> XFS at /var/lib/postgresql (disks.sh), if not there yet
#   2 packages     postgresql-16 (PG_VERSION below), pinned and held: an update is a planned restart (DB-SETUP.md)
#   3 cluster      16/main, C.UTF-8, data checksums on; systemd never starts it without the data volume mounted
#   4 settings     50-openg2p-<server>.conf -> conf.d/50-openg2p.conf; 60-openg2p-postgresql-<server>.conf -> sysctl
#                  (huge pages checked against what PostgreSQL needs before its first start)
#   5 start        or reload; a changed (restart) setting waits for RESTART=1 (install says which)
#   6 password     `postgres`: generated here into /root/.openg2p/postgres-password (root, 600); PostgreSQL gets only
#                  its SCRAM verifier. Never printed, never replaced once set
#   7 role check   pg-role-check on :8008 for HAProxy
#   8 firewall     ufw: SSH, and 8008 from the Kubernetes workers (pgbouncer/clients). 5432 is never opened to the
#                  network: only PgBouncer on this VM (installed next, hosts/pg/pgbouncer, adds 6432) and local checks
set -eu
d=$1 server=$2 action=${3:-check}
PG_MAJOR=16
PG_VERSION=16.16-0ubuntu0.24.04.1   # SANDBOX: 16.15 is no longer in Ubuntu's archive (prod: 16.15)
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
cd "$d"
host=$(hostname)
fail() { echo "ERROR ($host): $*" >&2; exit 1; }
note() { echo "-- $*"; }
warn() { echo "   WARNING: $*"; }

DATA=/var/lib/postgresql
PGDATA=$DATA/$PG_MAJOR/main
CONF=/etc/postgresql/$PG_MAJOR/main
LIVE_SETTINGS=$CONF/conf.d/50-openg2p.conf
LIVE_KERNEL=/etc/sysctl.d/60-openg2p-postgresql.conf
DROPIN=/etc/systemd/system/postgresql@.service.d/10-requires-pgdata-mount.conf
PW=/root/.openg2p/postgres-password
UNIT=postgresql@$PG_MAJOR-main
settings=50-openg2p-$server.conf
kernel=60-openg2p-postgresql-$server.conf

# --- what this VM is (from `servers`), and whether the files match it ---
line=$(sed 's/#.*//' servers | awk -v s="$server" '$1 == s')
[ -n "$line" ] || fail "$server is not in servers"
addr=$(echo "$line" | awk '{print $2}')
disks=$(echo "$line" | awk '{for (i = 3; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "")}')
ip -4 -o addr show | awk '{sub(/\/.*/, "", $4); print $4}' | grep -qx "$addr" \
  || fail "this VM does not have $server's address $addr (servers): wrong VM, nothing done"
[ -f "$settings" ] && [ -f "$kernel" ] || fail "missing $settings or $kernel"
grep -Eq "^cluster_name = '$server'" "$settings" || fail "$settings: cluster_name is not '$server'"
grep -E '^listen_addresses = ' "$settings" | grep -qF "$addr" || fail "$settings: listen_addresses does not name $addr"
clients=$(sed 's/#.*//' clients | tr -s ' \t' '\n\n' | grep -v '^$' || true)
[ -n "$clients" ] || fail "clients: no addresses"
for c in $clients; do echo "$c" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$' || fail "clients: not an IPv4 address or range: $c"; done

# --- helpers ---
pg() { (cd / && runuser -u postgres -- psql -XAtq -d postgres "$@"); }   # local socket, peer
installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q ' ok installed$'; }
held() { apt-mark showhold | grep -qx "$1"; }
cluster_exists() { [ -f "$CONF/postgresql.conf" ]; }
running() { systemctl is-active -q "$UNIT" && pg -c 'select 1' >/dev/null 2>&1; }
kv() { sed -n "s/^$1 *= *//p" "$2" | awk '{print $1}'; }   # a sysctl value from a file
pgc() { # PostgreSQL reads the installed configuration files and prints one setting; fails (with the reason) if invalid
  (cd / && runuser -u postgres -- /usr/lib/postgresql/$PG_MAJOR/bin/postgres -D "$PGDATA" \
     -c config_file="$CONF/postgresql.conf" -C "$1" 2>&1)
}
hp_need() { # huge pages PostgreSQL needs with the installed settings
  if running; then pg -c 'show shared_memory_size_in_huge_pages'; else pgc shared_memory_size_in_huge_pages; fi
}
# settings in the files that PostgreSQL could not apply, except those only waiting for a restart
BAD_SETTINGS="select coalesce(string_agg(f.sourcefile || ': ' || f.name || ' = ' || f.setting, ', '), '')
  from pg_file_settings f left join pg_settings s using (name) where f.error is not null and not coalesce(s.pending_restart, false)"
blank() { [ -b "$1" ] && [ -z "$(wipefs -n "$1" | tail -n +2)" ] && [ -z "$(lsblk -nr -o NAME "$1" | tail -n +2)" ]; }
ufw_on() { command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active'; }
aptq() { # quiet apt-get; its output only on failure
  log=$(mktemp)
  if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get -y -q -o Dpkg::Options::=--force-confold "$@" >"$log" 2>&1; then
    sed 's/^/   /' "$log"; rm -f "$log"; fail "apt-get $* failed"
  fi
  rm -f "$log"
}

show() {
  echo "== $host: $server ($addr)"
  # 1 data volume
  if mountpoint -q "$DATA"; then
    echo "   data volume: $(findmnt -no SOURCE,FSTYPE,SIZE "$DATA" | tr -s ' '), at $DATA"
  else
    b=""; for x in $disks; do if blank "$x"; then b="$b $x (blank)"; else b="$b $x (NOT blank or missing)"; fi; done
    echo "   data volume: none yet; install makes it from:$b"
  fi
  # 2 packages
  for p in postgresql-common postgresql-$PG_MAJOR postgresql-client-$PG_MAJOR; do
    if installed $p; then
      echo "   $p: $(dpkg-query -W -f='${Version}' $p)$(held $p && echo ', held' || echo ', NOT held')"
    else
      echo "   $p: not installed (apt candidate $(apt-cache policy $p | sed -n 's/^ *Candidate: //p'))"
    fi
  done
  if ! installed postgresql-$PG_MAJOR; then
    if apt-cache madison postgresql-$PG_MAJOR | grep -q "| $PG_VERSION |"; then echo "   install pins postgresql-$PG_MAJOR $PG_VERSION: available"
    else warn "postgresql-$PG_MAJOR $PG_VERSION is not in this VM's package lists (apt-get update runs first; else install stops)"; fi
  fi
  # 3 cluster
  if cluster_exists; then pg_lsclusters | sed 's/^/   /'; else echo "   cluster $PG_MAJOR/main: not created yet"; fi
  # 4 settings
  if [ -f "$LIVE_SETTINGS" ]; then
    if cmp -s "$settings" "$LIVE_SETTINGS"; then echo "   settings: same as $settings"; else echo "   settings: differ from $settings (install copies it)"; fi
  else echo "   settings: not installed yet"; fi
  if [ -f "$LIVE_KERNEL" ]; then
    if cmp -s "$kernel" "$LIVE_KERNEL"; then echo "   kernel: same as $kernel"; else echo "   kernel: differs from $kernel (install applies it)"; fi
  else echo "   kernel: not installed yet ($kernel)"; fi
  echo "   kernel now: nr_hugepages $(cat /proc/sys/vm/nr_hugepages), overcommit_memory $(cat /proc/sys/vm/overcommit_memory), swappiness $(cat /proc/sys/vm/swappiness); $(awk '/HugePages_(Total|Free|Rsvd)/ {printf "%s %s  ", $1, $2}' /proc/meminfo)"
  # 5 running
  if running; then
    pg -F ' ' -c "select 'running: PostgreSQL ' || current_setting('server_version') || ', cluster_name ' || current_setting('cluster_name')
      || ', listen ' || current_setting('listen_addresses') || ', max_connections ' || current_setting('max_connections')
      || ', shared_buffers ' || current_setting('shared_buffers') || ', data_checksums ' || current_setting('data_checksums')
      || ', huge pages needed ' || current_setting('shared_memory_size_in_huge_pages')" | sed 's/^/   /'
    r=$(pg -c "select string_agg(name, ' ') from pg_settings where pending_restart")
    [ -z "$r" ] || warn "changed, waiting for a restart: $r (install with RESTART=1 restarts PostgreSQL)"
    e=$(pg -c "$BAD_SETTINGS")
    [ -z "$e" ] || warn "not applied (invalid): $e"
    echo "   postgres password: $(pg -c "select case when rolpassword like 'SCRAM-SHA-256\$%' then 'set (SCRAM)' when rolpassword is null then 'NOT set' else 'set, NOT SCRAM' end from pg_authid where rolname = 'postgres'"), file $( [ -s "$PW" ] && stat -c '%U %a' "$PW" || echo 'missing')"
  elif cluster_exists; then echo "   PostgreSQL: not running"; fi
  # 7 role check
  if systemctl cat pg-role-check >/dev/null 2>&1; then
    echo "   role check: $(systemctl is-enabled pg-role-check 2>/dev/null || true)/$(systemctl is-active pg-role-check 2>/dev/null || true), /primary $(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8008/primary || true) (503 until PgBouncer runs), /replica $(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:8008/replica || true)"
  else echo "   role check: not installed"; fi
  # 8 firewall
  if ufw_on; then
    n8=0 n5=0; for c in $clients; do
      if ufw status | grep -Eq "^8008/tcp +ALLOW( IN)? +$c( |$)"; then n8=$((n8 + 1)); fi
      if ufw status | grep -Eq "^5432(/tcp)? +ALLOW( IN)? +$c( |$)"; then n5=$((n5 + 1)); fi
    done
    echo "   ufw: active; SSH $(ufw status | grep -Eq '^22/tcp +ALLOW( IN)? +Anywhere' && echo allowed || echo 'NOT allowed'); 8008 from $n8 of $(echo $clients | wc -w) workers; 5432 from $n5 (should be 0)"
  else echo "   ufw: not active"; fi
  if [ -f /var/log/postgresql/postgresql-$PG_MAJOR-main.log ]; then
    echo "   log: $(grep -cE ' (ERROR|FATAL|PANIC): ' /var/log/postgresql/postgresql-$PG_MAJOR-main.log || true) ERROR/FATAL/PANIC lines in postgresql-$PG_MAJOR-main.log"
  fi
}

install_pg() {
  echo "== $host: install $server"
  # 1 data volume
  if mountpoint -q "$DATA"; then note "data volume: already mounted"
  else
    [ -n "$disks" ] || fail "no data volume at $DATA and no disks for $server in servers"
    if cluster_exists || [ -d "$PGDATA" ]; then fail "PostgreSQL data exists on the root disk ($PGDATA) but no data volume is mounted: stopping"; fi
    note "data volume from $disks"
    sh disks.sh $disks
    mountpoint -q "$DATA" || fail "data volume not mounted at $DATA"
  fi

  # 2 packages: postgresql-common first, so createcluster.conf is set before the server package could make a cluster
  if ! installed postgresql-common; then note "apt: postgresql-common"; aptq update; aptq install postgresql-common; fi
  cc=/etc/postgresql-common/createcluster.conf
  sed -i -E "s/^#?[[:space:]]*create_main_cluster[[:space:]]*=.*/create_main_cluster = false/; s/^#?[[:space:]]*initdb_options[[:space:]]*=.*/initdb_options = '--data-checksums'/" "$cc"
  grep -qx 'create_main_cluster = false' "$cc" && grep -qx "initdb_options = '--data-checksums'" "$cc" \
    || fail "$cc: could not set create_main_cluster / initdb_options"
  if ! installed postgresql-$PG_MAJOR; then
    note "apt: postgresql-$PG_MAJOR $PG_VERSION"
    aptq update
    aptq install "postgresql-$PG_MAJOR=$PG_VERSION" "postgresql-client-$PG_MAJOR=$PG_VERSION"
  fi
  v=$(dpkg-query -W -f='${Version}' postgresql-$PG_MAJOR)
  [ "$v" = "$PG_VERSION" ] || fail "postgresql-$PG_MAJOR $v is installed; this script is for $PG_VERSION (DB-SETUP.md, packages)"
  apt-mark hold postgresql-$PG_MAJOR postgresql-client-$PG_MAJOR postgresql-common >/dev/null
  note "packages: postgresql-$PG_MAJOR $v, held"

  # 3 cluster; systemd starts PostgreSQL only with the data volume mounted (never on the empty root-disk directory)
  t=$(mktemp)
  printf '[Unit]\n# PostgreSQL data lives on the LVM volume; never start on the empty root-disk directory (hosts/pg/install.sh)\nRequiresMountsFor=%s\n' "$DATA" > "$t"
  if ! cmp -s "$t" "$DROPIN"; then install -D -m 0644 "$t" "$DROPIN"; systemctl daemon-reload; note "systemd: $UNIT requires the $DATA mount"; fi
  rm -f "$t"
  if ! cluster_exists; then
    chown postgres:postgres "$DATA"; chmod 0755 "$DATA"
    pg_createcluster --locale C.UTF-8 $PG_MAJOR main >/dev/null
    note "cluster $PG_MAJOR/main created (C.UTF-8, data checksums)"
  fi

  # 4 settings + kernel
  changed=0
  if ! cmp -s "$settings" "$LIVE_SETTINGS"; then
    prev=$CONF/50-openg2p.conf.prev   # outside conf.d: never read by PostgreSQL
    if [ -f "$LIVE_SETTINGS" ]; then cp -p "$LIVE_SETTINGS" "$prev"; else rm -f "$prev"; fi
    install -o postgres -g postgres -m 0644 "$settings" "$LIVE_SETTINGS"
    # PostgreSQL itself reads the files: an invalid value would otherwise stop it at its next restart or reboot
    if ! out=$(pgc data_directory); then
      if [ -f "$prev" ]; then cp -p "$prev" "$LIVE_SETTINGS"; else rm -f "$LIVE_SETTINGS"; fi
      echo "$out" | sed 's/^/   /'
      fail "$settings is not valid for PostgreSQL (above); the previous settings are back, nothing changed"
    fi
    changed=1; note "settings: $settings installed (checked by PostgreSQL; previous: $prev)"
  fi
  need=$(hp_need) || fail "could not ask PostgreSQL how many huge pages it needs"
  have=$(kv vm.nr_hugepages "$kernel")
  if [ "${have:-0}" -lt "$need" ]; then
    msg="$kernel: vm.nr_hugepages $have is below the $need PostgreSQL needs with $settings (put about $(( need * 103 / 100 )))"
    if running; then warn "$msg"; else fail "$msg; PostgreSQL not started"; fi
  fi
  if ! cmp -s "$kernel" "$LIVE_KERNEL"; then
    install -m 0644 "$kernel" "$LIVE_KERNEL"; note "kernel: $kernel installed"
  fi
  sysctl -q -p "$LIVE_KERNEL"
  got=$(cat /proc/sys/vm/nr_hugepages)
  [ "$got" -ge "$have" ] || warn "the kernel reserved only $got of $have huge pages (memory already fragmented: a reboot reserves them all)"

  # 5 start / reload / restart
  if ! running; then
    systemctl enable -q "$UNIT"; systemctl start "$UNIT"
    i=0; until running; do i=$((i + 1)); [ $i -lt 30 ] || fail "PostgreSQL does not start (journalctl -u $UNIT)"; sleep 1; done
    note "PostgreSQL started"
  elif [ $changed = 1 ]; then
    pg -c 'select pg_reload_conf()' >/dev/null; sleep 1; note "PostgreSQL reloaded"
  fi
  e=$(pg -c "$BAD_SETTINGS")
  [ -z "$e" ] || fail "PostgreSQL did not apply (invalid): $e"
  r=$(pg -c "select string_agg(name, ' ') from pg_settings where pending_restart")
  if [ -n "$r" ]; then
    if [ "${RESTART:-0}" = 1 ]; then note "restart for: $r"; systemctl restart "$UNIT"
      i=0; until running; do i=$((i + 1)); [ $i -lt 30 ] || fail "PostgreSQL does not start after the restart"; sleep 1; done
    fi   # otherwise the summary below names them
  fi
  [ "$(pg -c 'show data_checksums')" = on ] || warn "data checksums are off on this cluster (created before this script?)"
  [ "$(pg -c 'show cluster_name')" = "$server" ] || warn "cluster_name is not $server yet (restart pending?)"

  # 6 postgres password: generated here once; PostgreSQL gets only the SCRAM verifier
  install -d -o root -g root -m 0700 /root/.openg2p
  new=0
  if [ ! -s "$PW" ]; then
    (umask 077; openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 32 > "$PW"); new=1
    [ "$(wc -c < "$PW")" -eq 32 ] || fail "could not generate the password"
  fi
  chown root:root "$PW"; chmod 0600 "$PW"
  install -o root -g root -m 0700 scram-verifier.py /usr/local/sbin/pg-scram-verifier
  if [ $new = 1 ] || [ "$(pg -c "select rolpassword is null from pg_authid where rolname = 'postgres'")" = t ]; then
    python3 -I /usr/local/sbin/pg-scram-verifier postgres "$PW" "LOGIN SUPERUSER" | pg -v ON_ERROR_STOP=1 >/dev/null
    note "postgres password set from $PW (verifier only)"
  fi
  p=$(mktemp); chmod 0600 "$p"
  printf '127.0.0.1:5432:*:postgres:%s\n' "$(sed 's/[\\:]/\\&/g' "$PW")" > "$p"
  PGPASSFILE=$p psql "host=127.0.0.1 port=5432 dbname=postgres user=postgres connect_timeout=5" -XAtq \
    -c "select '-- sign-in as postgres over TCP (SCRAM): ok, ssl ' || ssl from pg_stat_ssl where pid = pg_backend_pid()" \
    || { rm -f "$p"; fail "signing in as postgres with $PW failed"; }
  rm -f "$p"

  # 7 role check (hosts/pg/pgbouncer/apply.sh keeps it up to date later)
  rc=0
  cmp -s pg-role-check.py /usr/local/bin/pg-role-check || { install -m 0755 pg-role-check.py /usr/local/bin/pg-role-check; rc=1; }
  cmp -s pg-role-check.service /etc/systemd/system/pg-role-check.service || { install -m 0644 pg-role-check.service /etc/systemd/system/pg-role-check.service; rc=1; }
  [ $rc = 0 ] || systemctl daemon-reload
  systemctl enable -q pg-role-check
  if [ $rc = 1 ] || ! systemctl is-active -q pg-role-check; then systemctl restart pg-role-check; note "role check (re)started on :8008"; fi

  # 8 firewall: SSH first, then the workers' role check; enabled last
  command -v ufw >/dev/null 2>&1 || aptq install ufw
  # SANDBOX: no 'ufw allow 22/tcp' (prod's line): here it would open SSH via ATI's public NAT; SSH is the bastion's rule
  for c in $clients; do ufw allow proto tcp from "$c" to any port 8008 comment 'PG role check for HAProxy, k8s worker' >/dev/null; done
  if ! ufw_on; then ufw --force enable >/dev/null; note "ufw enabled (default: deny incoming)"; fi

  show
}

case $action in
  check) show ;;
  install) install_pg ;;
  *) fail "unknown action $action (check, install)" ;;
esac
