#!/bin/sh
# Install or upgrade the A2C service on oan-cluster with plain Helm, from this repository's pin:
#   release a2c, namespace a2c, chart oan-a2c-service: environments/ati-sandbox/oan-a2c-service.chart ("<version> <sha256>"),
#   downloaded from oan-helm's staging channel (repository/staging/) and checked against that sha256.
# Values: environments/ati-sandbox/values/domain.yaml first, then values/oan-a2c-service.yaml (passed on stdin). The database is
# oan-service-db-01 through service-db.db-proxy (values/oan-a2c-service.yaml, DB-SETUP.md "service-db").
#
# Usage (from the repository root):
#   A2C_STORAGE_CLASS=<ReadWriteMany class> environments/ati-sandbox/install/a2c.sh      # local helm, KUBECONFIG -> oan-cluster
# Helm on a control-plane node: REMOTE runs a command there (the chart archive is copied with it), HELM is helm there,
# KUBECTL is kubectl there (for the checks before the install).
#   A2C_STORAGE_CLASS=<class> REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#   KUBECTL="ssh <cp-node> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati-sandbox/install/a2c.sh
# DRY=1: server-side dry run only (Secret contents hidden); lists what would be created. Nothing is applied.
#
# No --atomic: a failed FIRST install keeps what it created (the site database, generated Secrets), so it can be
# inspected and the same command re-run. HELM_TIMEOUT defaults to 30m.
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
release=a2c ns=a2c chart=oan-a2c-service values=values/oan-a2c-service.yaml
channel=${OAN_HELM_CHANNEL:-https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository/staging}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

storage=${A2C_STORAGE_CLASS:-}
[ -n "$storage" ] || die "set A2C_STORAGE_CLASS to a ReadWriteMany StorageClass (the Frappe sites volume; values/oan-a2c-service.yaml)"

read -r version want < oan-a2c-service.chart || true
[ -n "${version:-}" ] && [ -n "${want:-}" ] || die "oan-a2c-service.chart must be '<version> <sha256>'"
archive="$tmp/$chart-$version.tgz"
curl -fsSL --retry 3 -o "$archive" "$channel/$chart-$version.tgz"
[ "$(sha256 "$archive")" = "$want" ] || die "$chart-$version.tgz does not match its pinned sha256"
echo "== $release: $chart $version (sha256 ok), values $values, storage class $storage"

# Before Helm: everything the release needs but does not create must already be there.
echo "== checks"
missing=""
for s in oan-frappe-common-db ecr-creds; do
  $KUBECTL -n $ns get secret "$s" >/dev/null 2>&1 || missing="$missing $s"
done
[ -z "$missing" ] || die "missing Secrets in $ns:$missing (oan-frappe-common-db: values/oan-a2c-service.yaml; ecr-creds: add a2c to ecr.namespaces and upgrade ati-platform)"
$KUBECTL -n db-proxy get service service-db >/dev/null 2>&1 \
  || die "Service db-proxy/service-db is missing (ati-platform >= 0.7.0, DB-SETUP.md)"
$KUBECTL get storageclass "$storage" >/dev/null 2>&1 || die "StorageClass $storage not found"
echo "   Secrets present; db-proxy/service-db present; StorageClass $storage present"

if [ -n "${REMOTE:-}" ]; then
  target="/tmp/$chart-$version.tgz" domain=/tmp/ati-domain.yaml
  $REMOTE "cat > $target" < "$archive"
  $REMOTE "cat > $domain" < values/domain.yaml
else
  target=$archive domain=values/domain.yaml
fi

set -- --set "frappe.persistence.worker.storageClass=$storage"
if [ "${DRY:-0}" = 1 ]; then
  # Only kinds and names are printed (and --hide-secret keeps Secret data out of the output in any case).
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f - "$@" --dry-run=server --hide-secret < "$values" \
    | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
else
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f - "$@" --wait --timeout "${HELM_TIMEOUT:-30m}" < "$values"
  $HELM status "$release" -n "$ns" | head -6
fi
[ -n "${REMOTE:-}" ] && $REMOTE "rm -f $target $domain" || true
