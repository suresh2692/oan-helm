#!/bin/sh
# Install or upgrade Commons on oan-cluster with plain Helm, from this repository's pins (COMMONS.md):
#   base     -> release commons           chart openg2p-commons-base: environments/ati-sandbox/commons-base.chart
#               ("<version> <sha256>"), downloaded from OpenG2P's Helm repository and checked against that sha256
#               (OpenG2P can republish a version; the hash decides).
#   services -> release commons-services  chart openg2p-commons-services: environments/ati-sandbox/commons-services.chart
#               ("<version>"), the archive repository/openg2p-commons-services-<version>.tgz in this repository,
#               checked against repository/SHA256SUMS.
# Values: environments/ati-sandbox/values/domain.yaml (the environment's one domain setting) first, then the release's web
# addresses (values/hosts/commons-base.yaml / commons-services.yaml), then values/commons-base.yaml /
# commons-services.yaml (passed on stdin). Before Helm changes anything, install/hosts-check.sh checks the rendered
# release: every web address <name>-oan.<domain> (values/domain.yaml). No secret values: the charts generate their own
# passwords on the first install and keep them on upgrades; Secrets they need but do not create come from
# install/commons-secrets.sh.
#
# Usage (from the repository root):
#   environments/ati-sandbox/install/commons.sh base|services          # local helm, KUBECONFIG -> oan-cluster
# Helm on a control-plane node: REMOTE runs a command there (the chart archive is copied with it), HELM is helm there.
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati-sandbox/install/commons.sh base
# DRY=1: server-side dry run only (Secret contents hidden); lists what would be created. Nothing is applied.
#
# No --atomic: a failed FIRST install keeps what it created (database Secrets, Keycloak data), so it can be inspected
# and the same command re-run. HELM_TIMEOUT defaults to 30m.
set -eu
what=${1:?usage: commons.sh base|services}
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
root=$(cd ../.. && pwd)
HELM=${HELM:-helm}
ns=commons
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

case "$what" in
  base)
    release=commons chart=openg2p-commons-base values=values/commons-base.yaml hosts=values/hosts/commons-base.yaml
    # The chart's own Keycloak Gateway + route are fixed in its templates as keycloak.<domain>; keycloak-oan is routed
    # by ati-platform (ingress.routes).
    allow=keycloak
    read -r version want < commons-base.chart || true
    [ -n "${version:-}" ] && [ -n "${want:-}" ] || die "commons-base.chart must be '<version> <sha256>'"
    archive="$tmp/$chart-$version.tgz"
    curl -fsSL --retry 3 -o "$archive" "${OPENG2P_HELM_REPOSITORY:-https://openg2p.github.io/openg2p-helm}/$chart-$version.tgz"
    ;;
  services)
    release=commons-services chart=openg2p-commons-services values=values/commons-services.yaml
    hosts=values/hosts/commons-services.yaml allow=
    version=$(tr -d '[:space:]' < commons-services.chart)
    archive="$root/repository/$chart-$version.tgz"
    want=$(awk -v n="$chart-$version.tgz" '$2 == n {print $1}' "$root/repository/SHA256SUMS")
    [ -n "$want" ] || die "$chart-$version.tgz is not in repository/SHA256SUMS"
    ;;
  *) die "usage: commons.sh base|services" ;;
esac
[ "$(sha256 "$archive")" = "$want" ] || die "$chart-$version.tgz does not match its pinned sha256"
echo "== $release: $chart $version (sha256 ok), values $values"

echo "   domain: $(awk '/baseDomain:/{print $2}' values/domain.yaml) (values/domain.yaml)"

if [ -n "${REMOTE:-}" ]; then
  target="/tmp/$chart-$version.tgz" domain=/tmp/ati-domain.yaml hostsf=/tmp/ati-hosts-$release.yaml
  $REMOTE "cat > $target" < "$archive"
  $REMOTE "cat > $domain" < values/domain.yaml
  $REMOTE "cat > $hostsf" < "$hosts"
else
  target=$archive domain=values/domain.yaml hostsf=$hosts
fi

$HELM template "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - < "$values" | install/hosts-check.sh $allow

if [ "${DRY:-0}" = 1 ]; then
  # Only kinds and names are printed (and --hide-secret keeps Secret data out of the output in any case).
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - --dry-run=server --hide-secret < "$values" \
    | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
else
  $HELM upgrade --install "$release" "$target" -n "$ns" -f "$domain" -f "$hostsf" -f - --wait --timeout "${HELM_TIMEOUT:-30m}" < "$values"
  $HELM status "$release" -n "$ns" | head -6
fi
[ -n "${REMOTE:-}" ] && $REMOTE "rm -f $target $domain $hostsf" || true
