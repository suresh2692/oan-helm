#!/bin/sh
# Install or upgrade the ati-platform chart as release `ati-platform` in namespace infra, with
# environments/ati-sandbox/values/domain.yaml + values/ati-platform.yaml. Plain Helm, pinned. It installs the PUBLISHED
# package environments/ati-sandbox/repository/ati-platform-<version>.tgz (the one Rancher lists, RANCHER.md), after checking
# it matches charts/ati-platform; if the source changed, run install/publish-chart.sh (and bump the version) first.
#
#   environments/ati-sandbox/install/ati-platform.sh                 # local helm, KUBECONFIG -> oan-cluster
# Helm on another machine (e.g. a control-plane node): REMOTE runs a command there (the packaged chart is copied with
# it), HELM is the helm command there. Values are passed on stdin.
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati-sandbox/install/ati-platform.sh
# DIFF=1 only shows what would change (helm template with the cluster's state | kubectl diff, hooks left out), nothing
# is applied; set KUBECTL like HELM. Secret values show as ***.
#
# --take-ownership adopts objects first created with kubectl (manifests/*.yaml, 2026-11-30); harmless afterwards.
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
CHECK=1 install/publish-chart.sh
pkg=repository/ati-platform-$(awk '/^version:/{print $2; exit}' charts/ati-platform/Chart.yaml).tgz
# values/domain.yaml (the environment's one domain setting) goes first, then this release's values (on stdin).
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/ati-platform.tgz" < "$pkg"; chart=/tmp/ati-platform.tgz
  $REMOTE "cat > /tmp/ati-domain.yaml" < values/domain.yaml; domain=/tmp/ati-domain.yaml
else
  chart=$pkg; domain=values/domain.yaml
fi
if [ "${DIFF:-0}" = 1 ]; then
  $HELM template ati-platform "$chart" -n infra -f "$domain" -f - --dry-run=server --no-hooks < values/ati-platform.yaml \
    | $KUBECTL diff --server-side --force-conflicts -f - || true
  exit 0
fi
$HELM upgrade --install ati-platform "$chart" -n infra -f "$domain" -f - --take-ownership --wait --timeout 10m < values/ati-platform.yaml
$HELM status ati-platform -n infra | head -6
