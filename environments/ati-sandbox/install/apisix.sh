#!/bin/sh
# SANDBOX ONLY: APISIX in namespace api6-gateway (prod's was installed by ATI; apisix/values.yaml says how this matches it).
# Order: Gateway API CRDs (standard v1.2.1: prod has them through ATI's Traefik; APISIX Ingress Controller 2.2.0 fails
# every Ingress without them), APISIX's own CRDs, etcd, then release `apisix` (chart pinned by sha256 in
# oan-apisix-gateway.chart). Plain kubectl/Helm; idempotent.
#
#   REMOTE="ssh <node>" HELM="ssh <node> sudo helm --kubeconfig ..." KUBECTL="ssh <node> sudo kubectl --kubeconfig ..." \
#     environments/ati-sandbox/install/apisix.sh
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
HELM=${HELM:-helm}; KUBECTL=${KUBECTL:-kubectl}
set -- $(cat oan-apisix-gateway.chart); ver=$1 sum=$2
pkg=../../repository/oan-apisix-gateway-$ver.tgz   # the repository's own copy (same sha256 as openg2p-test's)
[ "$(shasum -a 256 "$pkg" | cut -d' ' -f1)" = "$sum" ] || { echo "$pkg does not match its sha256 pin" >&2; exit 1; }
echo "== Gateway API CRDs v1.2.1 (standard) and APISIX CRDs"
$KUBECTL apply --server-side -f - < apisix/gateway-api-v1.2.1-standard-install.yaml | sed 's/^/   /'
$KUBECTL apply --server-side -f - < apisix/apisix-ingress-controller-2.2.0-crds.yaml | sed 's/^/   /' | tail -3
echo "== namespace + etcd"
$KUBECTL get ns api6-gateway >/dev/null 2>&1 || $KUBECTL create ns api6-gateway
$KUBECTL apply -f - < apisix/apisix-etcd.yaml | sed 's/^/   /'
echo "== release apisix ($ver)"
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/oan-apisix-gateway.tgz" < "$pkg"; chart=/tmp/oan-apisix-gateway.tgz
else chart=$pkg; fi
$HELM upgrade --install apisix "$chart" -n api6-gateway -f - --wait --timeout 10m < apisix/values.yaml
$HELM status apisix -n api6-gateway | head -6
