#!/bin/sh
# Install or upgrade the Pula integration as release `oan-pula-integration` in namespace farmer-services, with
# values/oan-pula-integration.yaml (PULA.md). Plain Helm, pinned. It installs the PUBLISHED package
# environments/ati/repository/oan-pula-integration-<version>.tgz, after checking it matches charts/oan-pula-integration;
# if the source changed, run `install/publish-chart.sh oan-pula-integration` (and bump the version) first.
#
# Everything it creates is in farmer-services. Before it, in this order (PULA.md): the namespace (ATI, in Rancher),
# ati-platform with farmer-services in ecr.namespaces (Secret farmer-services/ecr-creds), install/pula-secrets.sh.
# It checks each on the cluster and stops before applying anything if one is missing.
#
# IMAGE_TAG is the ECR tag to run (the one staging runs; PULA.md, step 4). Required: no floating tag.
#
#   IMAGE_TAG=<tag> environments/ati/install/pula.sh                 # local helm, KUBECONFIG -> oan-cluster
#   IMAGE_TAG=<tag> REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     KUBECTL="ssh <cp-node> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
#     environments/ati/install/pula.sh
# DIFF=1 only shows what would change (helm template with the cluster's state | kubectl diff), nothing is applied.
# DRY=1 runs the install as a server-side dry run.
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
: "${IMAGE_TAG:?set IMAGE_TAG to the ECR tag to install (PULA.md, step 4)}"
case "$IMAGE_TAG" in *[!A-Za-z0-9._-]*|latest) echo "IMAGE_TAG '$IMAGE_TAG' is not a pinned tag" >&2; exit 2 ;; esac
NS=farmer-services
RELEASE=oan-pula-integration
CHART=oan-pula-integration

$KUBECTL get namespace "$NS" -o name >/dev/null || {
  echo "namespace $NS is missing: ATI creates it in Rancher (PULA.md, step 1)" >&2; exit 1; }
$KUBECTL -n "$NS" get secret ecr-creds -o name >/dev/null || {
  echo "$NS/ecr-creds is missing: add $NS to ecr.namespaces and run install/ati-platform.sh (PULA.md, step 2)" >&2; exit 1; }
$KUBECTL -n "$NS" get secret "$RELEASE" -o name >/dev/null || {
  echo "$NS/$RELEASE is missing: run install/pula-secrets.sh (PULA.md, step 3)" >&2; exit 1; }

CHECK=1 install/publish-chart.sh "$CHART"
pkg=repository/$CHART-$(awk '/^version:/{print $2; exit}' "charts/$CHART/Chart.yaml").tgz
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/$CHART.tgz" < "$pkg"; chart=/tmp/$CHART.tgz
else
  chart=$pkg
fi
if [ "${DIFF:-0}" = 1 ]; then
  $HELM template "$RELEASE" "$chart" -n "$NS" -f - --set image.tag="$IMAGE_TAG" --dry-run=server \
    < values/oan-pula-integration.yaml | $KUBECTL diff --server-side --force-conflicts -f - || true
  exit 0
fi
dry=
[ "${DRY:-0}" = 1 ] && dry=--dry-run=server
echo "installing $RELEASE ($pkg, image tag $IMAGE_TAG) in $NS${dry:+ (server dry run)}"
$HELM upgrade --install "$RELEASE" "$chart" -n "$NS" -f - --set image.tag="$IMAGE_TAG" \
  ${dry:---wait --timeout 10m} < values/oan-pula-integration.yaml
[ -n "$dry" ] && exit 0
$HELM status "$RELEASE" -n "$NS" | head -6
$KUBECTL get pods -n "$NS" -l app.kubernetes.io/instance="$RELEASE" -o wide
