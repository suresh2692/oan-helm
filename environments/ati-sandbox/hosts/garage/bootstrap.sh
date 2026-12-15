#!/bin/sh
# One-node Garage layout + OpenG2P's buckets and keys on oan-sandbox-01. Run as root: sh bootstrap.sh
# Adapted from oan-helm ati-onprem environments/ati/hosts/garage/bootstrap.sh (prod: 4 nodes, zones z1-z4).
# Buckets, keys and grants mirror openg2p-commons-base 2.3.4 templates/garage/init-job.yaml. Key secrets are never
# printed or written here: read them later with `garage key info <name> --show-secret` straight into the k8s Secret.
# Idempotent.
set -eu
G="garage -c /etc/garage.toml"
CAPACITY=58G             # garage-data is 60G
BUCKETS="odk-central default documents templates import-files export-files openg2p-geo novu consent-evidence"
RO_BUCKETS="default documents templates export-files"

version=$($G layout show 2>/dev/null | awk -F': *' 'tolower($0) ~ /current cluster layout version/ {print $2; exit}')
if [ "${version:-0}" = "0" ]; then
  id=$($G node id -q | cut -d@ -f1)
  $G layout assign "$id" -z z1 -c "$CAPACITY" -t oan-sandbox-01 >/dev/null
  $G layout apply --version 1
else
  echo "layout already at version $version; not changed"
fi

key_id() { $G key list 2>/dev/null | awk -v n="$1" '$3 == n {print $1; exit}'; }
ensure_key() { id=$(key_id "$1"); if [ -z "$id" ]; then $G key create "$1" >/dev/null; id=$(key_id "$1"); fi; echo "$id"; }
RW=$(ensure_key garage-key)
RO=$(ensure_key garage-readonly-key)
[ -n "$RW" ] && [ -n "$RO" ] || { echo "could not create keys"; exit 1; }

for b in $BUCKETS; do $G bucket info "$b" >/dev/null 2>&1 || $G bucket create "$b" >/dev/null; done
for b in $BUCKETS;    do $G bucket allow --read --write --owner "$b" --key "$RW" >/dev/null; done
for b in $RO_BUCKETS; do $G bucket allow --read --owner "$b" --key "$RO" >/dev/null; done

echo "== status";  $G status
echo "== buckets"; $G bucket list
echo "== keys (IDs and names only)"; $G key list
