#!/bin/sh
# Install or upgrade the livestock registry on oan-cluster with plain Helm, from this repository's pin:
#   release livestock-registry, namespace live, chart openg2p-livestock-registry: environments/ati-sandbox/livestock-registry.chart
#   ("<version> <sha256>"), downloaded from oan-helm's staging channel (repository/staging/, the Rancher repository
#   oan-staging) and checked against that sha256 (a channel never replaces a version; the hash decides anyway).
# Values: environments/ati-sandbox/values/domain.yaml (the environment's one domain setting) first, then the release's web
# addresses (values/hosts/livestock.yaml), then values/livestock.yaml (passed on stdin). Before Helm changes anything,
# install/hosts-check.sh checks the rendered release: every web address <name>-oan.<domain> (values/domain.yaml). No
# secret values: the chart generates the livestock database passwords on the first install and keeps
# them; the Secrets it needs but does not create come from install/livestock-secrets.sh.
#
# Usage (from the repository root):
#   environments/ati-sandbox/install/livestock.sh                  # local helm, KUBECONFIG -> oan-cluster
# Helm on a control-plane node: REMOTE runs a command there (the chart archive is copied with it), HELM is helm there,
# KUBECTL is kubectl there (for the checks before the install).
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#   KUBECTL="ssh <cp-node> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati-sandbox/install/livestock.sh
# DRY=1: server-side dry run only (Secret contents hidden); lists what would be created. Nothing is applied.
#
# No --atomic: a failed FIRST install keeps what it created (databases, generated passwords), so it can be inspected and
# the same command re-run. HELM_TIMEOUT defaults to 30m.
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
release=livestock-registry ns=live chart=openg2p-livestock-registry values=values/livestock.yaml hosts=values/hosts/livestock.yaml
channel=${OAN_HELM_CHANNEL:-https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository/staging}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

read -r version want < livestock-registry.chart || true
[ -n "${version:-}" ] && [ -n "${want:-}" ] || die "livestock-registry.chart must be '<version> <sha256>'"
archive="$tmp/$chart-$version.tgz"
curl -fsSL --retry 3 -o "$archive" "$channel/$chart-$version.tgz"
[ "$(sha256 "$archive")" = "$want" ] || die "$chart-$version.tgz does not match its pinned sha256"
echo "== $release: $chart $version (sha256 ok), values $values"
echo "   domain: $(awk '/baseDomain:/{print $2}' values/domain.yaml) (values/domain.yaml)"

# Before Helm: everything the release needs but does not create must already be there (values/livestock.yaml header).
echo "== checks"
missing=""
for s in registry-db-admin commons-keycloak master-data-db-user awe-db-user commons-services-staff-portal \
         audit-manager consent-manager commons-minio ecr-creds; do
  $KUBECTL -n $ns get secret "$s" >/dev/null 2>&1 || missing="$missing $s"
done
[ -z "$missing" ] || die "missing Secrets in $ns:$missing (install/livestock-secrets.sh; commons-minio and ecr-creds come from commons-services and ati-platform)"
$KUBECTL -n $ns get service commons-services-awe >/dev/null 2>&1 \
  || die "missing Service $ns/commons-services-awe (the db-seed hook waits for it; install/livestock-secrets.sh makes it)"
ready=$($KUBECTL -n db-proxy get deploy db-router -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
[ "${ready:-0}" -ge 1 ] || die "the database router db-proxy/db-router is not ready (ati-platform >= 0.5.0, FARMER.md)"
echo "   Secrets and alias present; db-router ready ($ready)"

if [ -n "${REMOTE:-}" ]; then
  target="/tmp/$chart-$version.tgz" domain=/tmp/ati-domain.yaml hostsf=/tmp/ati-hosts-$release.yaml
  $REMOTE "cat > $target" < "$archive"
  $REMOTE "cat > $domain" < values/domain.yaml
  $REMOTE "cat > $hostsf" < "$hosts"
else
  target=$archive domain=values/domain.yaml hostsf=$hosts
fi

$HELM template "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - < "$values" | install/hosts-check.sh

if [ "${DRY:-0}" = 1 ]; then
  # Only kinds and names are printed (and --hide-secret keeps Secret data out of the output in any case).
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - --dry-run=server --hide-secret < "$values" \
    | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
else
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - --wait --timeout "${HELM_TIMEOUT:-30m}" < "$values"
  $HELM status "$release" -n "$ns" | head -6
fi
[ -n "${REMOTE:-}" ] && $REMOTE "rm -f $target $domain $hostsf" || true
