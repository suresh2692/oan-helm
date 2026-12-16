#!/bin/sh
# SANDBOX ONLY: install or upgrade the OAN sandbox platform (release oan-sandbox, namespace sandbox-platform) with plain
# Helm, the way install/farmer.sh does a registry: chart oan-sandbox pinned in oan-sandbox.chart ("<version> <sha256>"),
# downloaded from oan-helm's staging channel and checked against that sha256; values/domain.yaml first, then
# values/oan-sandbox.yaml (on stdin); install/hosts-check.sh checks the render first.
#
#   REMOTE="ssh <node>" HELM="ssh <node> sudo helm --kubeconfig ..." KUBECTL="ssh <node> sudo kubectl --kubeconfig ..." \
#     environments/ati-sandbox/install/sandbox-platform.sh        (or on the VM: install/run-on-vm.sh sandbox-platform)
# DRY=1: server-side dry run only (kinds and names). HELM_TIMEOUT defaults to 15m.
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
release=oan-sandbox ns=sandbox-platform chart=oan-sandbox values=values/oan-sandbox.yaml
channel=${OAN_HELM_CHANNEL:-https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository/staging}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

read -r version want < oan-sandbox.chart || true
[ -n "${version:-}" ] && [ -n "${want:-}" ] || die "oan-sandbox.chart must be '<version> <sha256>'"
archive="$tmp/$chart-$version.tgz"
curl -fsSL --retry 3 -o "$archive" "$channel/$chart-$version.tgz"
[ "$(sha256 "$archive")" = "$want" ] || die "$chart-$version.tgz does not match its pinned sha256"
echo "== $release: $chart $version (sha256 ok), values $values"

echo "== checks"
$KUBECTL get namespace $ns >/dev/null 2>&1 || die "namespace $ns is missing"
missing=""
for s in oan-frappe-common-db ecr-creds; do
  $KUBECTL -n $ns get secret "$s" >/dev/null 2>&1 || missing="$missing $s"
done
[ -z "$missing" ] || die "missing Secrets in $ns:$missing (oan-frappe-common-db: install/frappe-db-secret.sh; ecr-creds: $ns in ati-platform's ecr.namespaces)"
$KUBECTL -n db-proxy get service service-db >/dev/null 2>&1 || die "Service db-proxy/service-db is missing (ati-platform)"
echo "   Secrets present; db-proxy/service-db present"

if [ -n "${REMOTE:-}" ]; then
  target="/tmp/$chart-$version.tgz" domain=/tmp/ati-domain.yaml
  $REMOTE "cat > $target" < "$archive"
  $REMOTE "cat > $domain" < values/domain.yaml
else
  target=$archive domain=values/domain.yaml
fi
$HELM template "$release" "$target" -n "$ns" -f "$domain" -f - < "$values" | install/hosts-check.sh
if [ "${DRY:-0}" = 1 ]; then
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f - --dry-run=server --hide-secret < "$values" \
    | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
else
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f - --wait --timeout "${HELM_TIMEOUT:-15m}" < "$values"
  $HELM status "$release" -n "$ns" | head -6
fi
[ -n "${REMOTE:-}" ] && $REMOTE "rm -f $target $domain" || true
