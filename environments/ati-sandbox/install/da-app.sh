#!/bin/sh
# Install or upgrade the DA services and the DA app UI on oan-cluster with plain Helm, from this repository's pins. Three
# releases in namespace da-app, as on the develop services cluster (DA-APP.md):
#   da-services          chart oan-da-services          values/da-services.yaml          (Frappe)
#   da-services-gateway  chart oan-da-services-gateway  values/da-services-gateway.yaml  (APISIX routes)
#   da-app-ui            chart oan-da-app-ui            values/da-app-ui.yaml            (UI, Ingress class apisix)
# Not the DA registry (release da-registry, install/da.sh).
# Each chart is pinned in environments/ati-sandbox/<chart>.chart ("<version> <sha256>"), downloaded from oan-helm's staging
# channel (repository/staging/) and checked against that sha256. Values: values/domain.yaml first, then the release's
# web addresses (values/hosts/<release>.yaml), then the release's file (passed on stdin). Before Helm changes a release,
# install/hosts-check.sh checks its render: every web address <name>-oan.<domain> (HOSTS.md). The public names reach
# APISIX through ati-platform's ingress.routes (values/ati-platform.yaml).
#
# Usage (from the repository root):
#   environments/ati-sandbox/install/da-app.sh                         # local helm, KUBECONFIG -> oan-cluster
# Helm on a control-plane node: REMOTE runs a command there (the chart archives are copied with it), HELM is helm there,
# KUBECTL is kubectl there (for the checks before the install).
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#   KUBECTL="ssh <cp-node> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati-sandbox/install/da-app.sh
# ONLY=<release> installs just that one. DRY=1: server-side dry run only (Secret contents hidden); lists what would be
# created. Nothing is applied.
#
# No --atomic: a failed FIRST install keeps what it created (the site database, generated Secrets), so it can be
# inspected and the same command re-run. HELM_TIMEOUT defaults to 30m.
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
ns=da-app
channel=${OAN_HELM_CHANNEL:-https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository/staging}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

# Before Helm: everything the releases need but do not create must already be there.
echo "== checks"
$KUBECTL get namespace $ns >/dev/null 2>&1 || die "namespace $ns is missing (created by ATI in Rancher)"
if ! $KUBECTL -n $ns get secret oan-frappe-common-db >/dev/null 2>&1; then
  # The same service-db postgres password as A2C's; copied Secret to Secret, never printed.
  $KUBECTL -n a2c get secret oan-frappe-common-db >/dev/null 2>&1 \
    || die "Secret oan-frappe-common-db is missing in $ns and in a2c (values/da-services.yaml)"
  echo "   copying Secret oan-frappe-common-db from a2c"
  [ "${DRY:-0}" = 1 ] || $KUBECTL -n a2c get secret oan-frappe-common-db -o go-template='apiVersion: v1
kind: Secret
metadata:
  name: oan-frappe-common-db
  namespace: '"$ns"'
  annotations:
    oan.org/copied-from: a2c/oan-frappe-common-db
type: {{ .type }}
data:
{{- range $k, $v := .data }}
  {{ $k }}: {{ $v }}
{{- end }}
' | $KUBECTL apply -f - >/dev/null
fi
$KUBECTL -n $ns get secret ecr-creds >/dev/null 2>&1 \
  || die "Secret ecr-creds is missing in $ns (add $ns to ecr.namespaces in values/ati-platform.yaml and upgrade ati-platform)"
$KUBECTL -n db-proxy get service service-db >/dev/null 2>&1 \
  || die "Service db-proxy/service-db is missing (ati-platform >= 0.7.0, DB-SETUP.md)"
$KUBECTL -n api6-gateway get service apisix-gateway >/dev/null 2>&1 || die "APISIX (api6-gateway/apisix-gateway) is missing"
$KUBECTL get storageclass nfs-csi >/dev/null 2>&1 || die "StorageClass nfs-csi not found"
echo "   Secrets present; service-db, APISIX and nfs-csi present"

if [ -n "${REMOTE:-}" ]; then
  domain=/tmp/ati-domain.yaml
  $REMOTE "cat > $domain" < values/domain.yaml
else
  domain=values/domain.yaml
fi

# release chart values; in install order (the gateway's routes name the service's Services).
for r in "da-services oan-da-services values/da-services.yaml" \
         "da-services-gateway oan-da-services-gateway values/da-services-gateway.yaml" \
         "da-app-ui oan-da-app-ui values/da-app-ui.yaml"; do
  set -- $r; release=$1 chart=$2 values=$3 hosts=values/hosts/$1.yaml
  [ -z "${ONLY:-}" ] || [ "$ONLY" = "$release" ] || continue

  read -r version want < "$chart.chart" || true
  [ -n "${version:-}" ] && [ -n "${want:-}" ] || die "$chart.chart must be '<version> <sha256>'"
  archive="$tmp/$chart-$version.tgz"
  curl -fsSL --retry 3 -o "$archive" "$channel/$chart-$version.tgz"
  [ "$(sha256 "$archive")" = "$want" ] || die "$chart-$version.tgz does not match its pinned sha256"
  echo "== $release: $chart $version (sha256 ok), values $values"

  if [ -n "${REMOTE:-}" ]; then
    target="/tmp/$chart-$version.tgz" hostsf="/tmp/ati-hosts-$release.yaml"
    $REMOTE "cat > $target" < "$archive"
    $REMOTE "cat > $hostsf" < "$hosts"
  else
    target=$archive hostsf=$hosts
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
  [ -n "${REMOTE:-}" ] && $REMOTE "rm -f $target $hostsf" || true
done
[ -n "${REMOTE:-}" ] && $REMOTE "rm -f $domain" || true
