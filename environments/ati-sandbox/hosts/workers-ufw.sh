#!/bin/sh
# Runs ON a PostgreSQL or Garage VM as root (hosts/workers-firewall.sh sends it with the worker list). Makes ufw's
# worker rules match the list `clients` (oan-cluster workers, hosts/pg/pgbouncer/clients):
#   - each listed address may reach each port (rule added with the port's comment when missing);
#   - a rule on one of these ports whose comment marks it as a worker rule ("worker", or the start of the port's
#     comment) and whose address or range is no longer listed is removed (Rancher replaced the workers: their old
#     addresses go back to the subnet DHCP, to other VMs).
# Other rules (SSH, Garage RPC, replication, anything else) are never touched. `clients` may hold addresses or ranges.
#
#   sh workers-ufw.sh <dir> <check|apply> <port>=<comment> ...
set -eu
d=$1 action=$2; shift 2
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
host=$(hostname)
fail() { echo "ERROR ($host): $*" >&2; exit 1; }
case $action in check|apply) ;; *) fail "action must be check or apply" ;; esac
[ $# -ge 1 ] || fail "no <port>=<comment>"
clients=$(sed 's/#.*//' "$d/clients" | tr -s ' \t' '\n\n' | grep -v '^$' || true)
[ -n "$clients" ] || fail "clients: no addresses"
for c in $clients; do echo "$c" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$' || fail "clients: not an IPv4 address or range: $c"; done
command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active' || fail "ufw is not active"

# "<number> <port> <address> <comment>" for every ALLOW IN rule on <port>/tcp (or <port>) from one IPv4 address or range.
rules() {
  ufw status numbered | awk -v p="$1" '/^\[/ {
    n = $0; sub(/^\[ */, "", n); sub(/\].*/, "", n)
    r = $0; sub(/^\[[^]]*\] */, "", r); cm = ""; i = index(r, "#"); if (i) { cm = substr(r, i + 2); r = substr(r, 1, i - 1) }
    split(r, f, /[ \t]+/)
    if ((f[1] == p "/tcp" || f[1] == p) && f[2] == "ALLOW" && f[3] == "IN" && f[4] ~ /^[0-9.]+(\/[0-9]+)?$/) print n, p, f[4], cm
  }'
}
listed() { echo "$clients" | grep -qx "$1"; }
# Numbers of the worker rules on <port> for addresses no longer listed, highest first (ufw renumbers after a delete).
# A worker rule: its comment has "worker", or is the start of this port's comment (rules made by hand before these
# scripts, e.g. "PG role check for HAProxy").
stale() {
  rules "$1" | while read -r num p a cm; do
    case $cm in (*worker*) ;; ("") continue ;; (*) case $2 in ("$cm"*) ;; (*) continue ;; esac ;; esac
    listed "$a" || echo "$num"
  done | sort -rn
}

echo "== $host ($action)"
changes=0
for pc in "$@"; do
  port=${pc%%=*} comment=${pc#*=}
  for c in $clients; do
    if rules "$port" | awk -v c="$c" '$3 == c {f = 1} END {exit !f}'; then echo "   keep   $port from $c"
    else
      echo "   add    $port from $c ($comment)"; changes=$((changes + 1))
      [ "$action" = check ] || ufw allow proto tcp from "$c" to any port "$port" comment "$comment" >/dev/null
    fi
  done
  for n in $(stale "$port" "$comment"); do
    echo "   remove $(rules "$port" | awk -v n="$n" '$1 == n {a = $3; $1 = $2 = $3 = ""; sub(/^ +/, ""); print n ": " a " (" $0 ")"}' | sed "s/^/$port from rule /")"
    changes=$((changes + 1))
    [ "$action" = check ] || ufw --force delete "$n" >/dev/null
  done
done
echo "   $changes change(s)$( [ "$action" = check ] && echo ' would be made' || echo ' made')"
