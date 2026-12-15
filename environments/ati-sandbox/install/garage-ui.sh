#!/bin/sh
# Install or upgrade the garage-ui chart as release `garage-ui` in namespace infra, with
# environments/ati-sandbox/values/domain.yaml + values/garage-ui.yaml (GARAGE-UI.md). Plain Helm, pinned. It installs the
# PUBLISHED package environments/ati-sandbox/repository/garage-ui-<version>.tgz (the one Rancher lists), after checking it
# matches charts/garage-ui; if the source changed, run `install/publish-chart.sh garage-ui` (and bump the version) first.
#
# Order: after ati-platform (Service infra/garage-admin, the ingress Gateway) and Commons (Keycloak and its admin
# Secret), and after install/garage-ui-token.sh (Secret infra/garage-ui-admin-token). The chart checks each of these on
# the cluster and stops before applying anything if one is missing.
#
#   environments/ati-sandbox/install/garage-ui.sh                 # local helm, KUBECONFIG -> oan-cluster
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati-sandbox/install/garage-ui.sh
# DIFF=1 only shows what would change (helm template with the cluster's state | kubectl diff, the Keycloak Job left
# out), nothing is applied; set KUBECTL like HELM. Secret values show as ***.
#
# --take-ownership adopts the objects ati-platform 0.9.0 made (the UI was part of it until 0.10.0); harmless afterwards.
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
CHECK=1 install/publish-chart.sh garage-ui
pkg=repository/garage-ui-$(awk '/^version:/{print $2; exit}' charts/garage-ui/Chart.yaml).tgz
# values/domain.yaml (the environment's one domain setting) goes first, then this release's values (on stdin).
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/garage-ui.tgz" < "$pkg"; chart=/tmp/garage-ui.tgz
  $REMOTE "cat > /tmp/ati-domain.yaml" < values/domain.yaml; domain=/tmp/ati-domain.yaml
else
  chart=$pkg; domain=values/domain.yaml
fi
if [ "${DIFF:-0}" = 1 ]; then
  $HELM template garage-ui "$chart" -n infra -f "$domain" -f - --dry-run=server --no-hooks < values/garage-ui.yaml \
    | $KUBECTL diff --server-side --force-conflicts -f - || true
  exit 0
fi
$HELM upgrade --install garage-ui "$chart" -n infra -f "$domain" -f - --take-ownership --wait --timeout 10m < values/garage-ui.yaml
$HELM status garage-ui -n infra | head -6
