#!/bin/sh
# Install or upgrade the NIDP integration (oan-nidp-integration) as release `oan-nidp-integration` in namespace
# farmer-services, with environments/ati/values/nidp.yaml (NIDP.md). Plain Helm, pinned. It installs the PUBLISHED
# package environments/ati/repository/nidp-<version>.tgz (the one Rancher lists), after checking it matches
# charts/nidp; if the source changed, run `install/publish-chart.sh nidp` (and bump the version) first.
#
# Order: after ati-platform (farmer-services in ecr.namespaces: Secret ecr-creds; db-proxy) and after
# install/land-api-secrets.sh (the admin Secrets in farmer-services); with gen2.accounts also after Commons (Partner
# Management) and the farmer registry. The chart checks the Secrets and Services on the cluster and stops before
# applying anything if one is missing; its setup Job (pre-install/pre-upgrade hook) runs before the pod starts.
#
#   environments/ati/install/nidp.sh                 # local helm, KUBECONFIG -> oan-cluster
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati/install/nidp.sh
# DIFF=1 only shows what would change (helm template with the cluster's state | kubectl diff, the setup Job left out),
# nothing is applied. Set KUBECTL like HELM (also used after an upgrade, to restart the pod if its Secret changed).
# Secret values show as ***.
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
rel=oan-nidp-integration ns=farmer-services
CHECK=1 install/publish-chart.sh nidp
pkg=repository/nidp-$(awk '/^version:/{print $2; exit}' charts/nidp/Chart.yaml).tgz
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/nidp.tgz" < "$pkg"; chart=/tmp/nidp.tgz
else
  chart=$pkg
fi
if [ "${DIFF:-0}" = 1 ]; then
  $HELM template $rel "$chart" -n $ns -f - --dry-run=server --no-hooks < values/nidp.yaml \
    | $KUBECTL diff -n $ns --server-side --force-conflicts -f - || true   # -n: the service's chart leaves namespace out
  exit 0
fi
# The pod reads the Secret as environment variables, which only a restart reloads (the service's chart rolls its pod
# on ConfigMap changes only): if the upgrade changed the Secret, restart it.
secret_rv() { $KUBECTL -n $ns get secret oan-nidp-integration -o jsonpath='{.metadata.resourceVersion}' 2>/dev/null || true; }
before=$(secret_rv)
$HELM upgrade --install $rel "$chart" -n $ns -f - --wait --timeout 15m < values/nidp.yaml
after=$(secret_rv)
if [ -n "$before" ] && [ "$before" != "$after" ]; then
  echo "Secret oan-nidp-integration changed: restarting the pod"
  $KUBECTL -n $ns rollout restart deployment -l app.kubernetes.io/instance=$rel
  $KUBECTL -n $ns rollout status deployment -l app.kubernetes.io/instance=$rel --timeout 10m
fi
$HELM status $rel -n $ns | head -6
