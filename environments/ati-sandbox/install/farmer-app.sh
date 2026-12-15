#!/bin/sh
# Install or upgrade the farmer app (mobile BFF, oan_farmer_app_service) on oan-cluster with plain Helm: two releases in
# namespace farmer-app (FARMER-APP.md), each from this repository's pin ("<version> <sha256>"), checked against that
# sha256:
#   farmer-app          chart oan-farmer-app-service (oan-farmer-app-service.chart), oan-helm's staging channel
#   farmer-app-gateway  chart oan-farmer-app-gateway (oan-farmer-app-gateway.chart), oan-helm's develop channel (the
#                       only one it is published to; its routes are the same as the app's staging branch)
# Values: values/domain.yaml first, then (app) values/hosts/farmer-app.yaml + values/oan-farmer-app-service.yaml, or
# (gateway) values/oan-farmer-app-gateway.yaml, then the public API address built here from values/domain.yaml:
# farmer-app-service<hostSuffix>.<baseDomain> (Frappe's host_name; the gateway's `hosts`). Before Helm changes anything,
# install/hosts-check.sh checks both renders: every web address <name>-oan.<domain>.
#
# Usage (from the repository root):
#   environments/ati-sandbox/install/farmer-app.sh                 # local helm, KUBECONFIG -> oan-cluster
# Helm on a control-plane node: REMOTE runs a command there (archives and values files are copied with it), HELM is
# helm there, KUBECTL is kubectl there (for the checks before the install).
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#   KUBECTL="ssh <cp-node> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati-sandbox/install/farmer-app.sh
# DRY=1: server-side dry run only (Secret contents hidden); lists what would be created. Nothing is applied.
#
# No --atomic: a failed FIRST install keeps what it created (the site database, generated Secrets), so it can be
# inspected and the same command re-run. HELM_TIMEOUT (app) defaults to 30m; the gateway gets 5m.
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
ns=farmer-app
app_release=farmer-app gw_release=farmer-app-gateway
app_chart=oan-farmer-app-service gw_chart=oan-farmer-app-gateway
app_values=values/oan-farmer-app-service.yaml gw_values=values/oan-farmer-app-gateway.yaml hosts=values/hosts/farmer-app.yaml
base=${OAN_HELM_BASE:-https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
die() { echo "$*" >&2; exit 1; }

fetch() {   # fetch <chart> <channel>: downloads the pinned archive to $tmp, checks its sha256, prints its path
  read -r v w < "$1.chart" || true
  [ -n "${v:-}" ] && [ -n "${w:-}" ] || die "$1.chart must be '<version> <sha256>'"
  curl -fsSL --retry 3 -o "$tmp/$1-$v.tgz" "$base/$2/$1-$v.tgz"
  [ "$(sha256 "$tmp/$1-$v.tgz")" = "$w" ] || die "$1-$v.tgz does not match its pinned sha256"
  echo "$tmp/$1-$v.tgz"
}
app_archive=$(fetch $app_chart staging)
gw_archive=$(fetch $gw_chart develop)

domain_name=$(awk '/^[[:space:]]*baseDomain:/{gsub(/["'\'']/, "", $2); print $2}' values/domain.yaml)
suffix=$(awk '/^[[:space:]]*hostSuffix:/{gsub(/["'\'']/, "", $2); print $2}' values/domain.yaml)
[ -n "$domain_name" ] || die "global.baseDomain not found in values/domain.yaml"
prefix=$(awk '/^[[:space:]]*hostPrefix:/{gsub(/["'\'']/, "", $2); print $2}' values/domain.yaml)   # SANDBOX: "sandbox-"
api="${prefix}farmer-app-service$suffix.$domain_name"
printf 'frappe:\n  siteConfig:\n    values:\n      host_name: https://%s\n' "$api" > "$tmp/app-public.yaml"
printf 'hosts:\n- %s\n' "$api" > "$tmp/gw-public.yaml"
echo "== $app_release: $(basename "$app_archive") (sha256 ok); $gw_release: $(basename "$gw_archive") (sha256 ok)"
echo "   public API address: https://$api (values/domain.yaml)"

# Before Helm: everything the releases need but do not create must already be there (FARMER-APP.md).
echo "== checks"
$KUBECTL get namespace $ns >/dev/null 2>&1 || die "namespace $ns does not exist: create it in Rancher (FARMER-APP.md)"
missing=""
for s in oan-frappe-common-db ecr-creds; do
  $KUBECTL -n $ns get secret "$s" >/dev/null 2>&1 || missing="$missing $s"
done
[ -z "$missing" ] || die "missing Secrets in $ns:$missing (oan-frappe-common-db: install/frappe-db-secret.sh; ecr-creds: farmer-app in ati-platform's ecr.namespaces)"
$KUBECTL -n db-proxy get service service-db >/dev/null 2>&1 || die "Service db-proxy/service-db is missing (ati-platform >= 0.7.0)"
storage=$(awk '/storageClass:/{print $2; exit}' "$app_values")
$KUBECTL get storageclass "$storage" >/dev/null 2>&1 || die "StorageClass $storage not found"
for s in apisix-gateway apisix-redis-master; do
  $KUBECTL -n api6-gateway get service $s >/dev/null 2>&1 || die "Service api6-gateway/$s is missing (ATI's APISIX release)"
done
$KUBECTL get ingressclass apisix >/dev/null 2>&1 || die "IngressClass apisix is missing (ATI's APISIX release)"
echo "   namespace, Secrets, service-db, StorageClass $storage and APISIX present"

if [ -n "${REMOTE:-}" ]; then
  r=/tmp/ati-farmer-app
  $REMOTE "rm -rf $r && mkdir -m 700 $r"
  for f in "$app_archive" "$gw_archive" "$tmp/app-public.yaml" "$tmp/gw-public.yaml"; do $REMOTE "cat > $r/$(basename "$f")" < "$f"; done
  $REMOTE "cat > $r/domain.yaml" < values/domain.yaml
  $REMOTE "cat > $r/hosts.yaml" < "$hosts"
  $REMOTE "cat > $r/gw-values.yaml" < "$gw_values"
  app_target=$r/$(basename "$app_archive") gw_target=$r/$(basename "$gw_archive")
  domain=$r/domain.yaml hostsf=$r/hosts.yaml app_pub=$r/app-public.yaml gw_pub=$r/gw-public.yaml gwv=$r/gw-values.yaml
else
  app_target=$app_archive gw_target=$gw_archive domain=values/domain.yaml hostsf=$hosts
  app_pub=$tmp/app-public.yaml gw_pub=$tmp/gw-public.yaml gwv=$gw_values
fi

# The app's values go on stdin; the gateway's values file is copied (one stdin per command).
$HELM template "$app_release" "$app_target" -n "$ns" -f "$domain" -f "$hostsf" -f - -f "$app_pub" < "$app_values" | install/hosts-check.sh
$HELM template "$gw_release" "$gw_target" -n "$ns" -f "$domain" -f "$gwv" -f "$gw_pub" < /dev/null | install/hosts-check.sh

if [ "${DRY:-0}" = 1 ]; then
  # Only kinds and names are printed (and --hide-secret keeps Secret data out of the output in any case).
  $HELM upgrade --install "$app_release" "$app_target" -n "$ns" -f "$domain" -f "$hostsf" -f - -f "$app_pub" \
    --dry-run=server --hide-secret < "$app_values" | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
  $HELM upgrade --install "$gw_release" "$gw_target" -n "$ns" -f "$domain" -f "$gwv" -f "$gw_pub" \
    --dry-run=server < /dev/null | awk '/^kind: /{k=$2} /^  name: /{if(k){print k, $2; k=""}}' | sort | uniq -c | sort -k2
else
  $HELM upgrade --install "$app_release" "$app_target" -n "$ns" -f "$domain" -f "$hostsf" -f - -f "$app_pub" \
    --wait --timeout "${HELM_TIMEOUT:-30m}" < "$app_values"
  $HELM status "$app_release" -n "$ns" | head -6
  $HELM upgrade --install "$gw_release" "$gw_target" -n "$ns" -f "$domain" -f "$gwv" -f "$gw_pub" \
    --wait --timeout 5m < /dev/null
  $HELM status "$gw_release" -n "$ns" | head -6
fi
[ -n "${REMOTE:-}" ] && $REMOTE "rm -rf $r" || true
