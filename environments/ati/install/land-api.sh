#!/bin/sh
# Install or upgrade the land API (oan-land-api-integration) as release `oan-land-api-integration` in namespace
# farmer-services, with environments/ati/values/domain.yaml + values/land-api.yaml + values/land-api-mapping.yaml
# (LAND-API.md). Plain Helm, pinned. It installs the PUBLISHED package environments/ati/repository/land-api-<version>.tgz
# (the one Rancher lists), after checking it matches charts/land-api; if the source changed, run
# `install/publish-chart.sh land-api` (and bump the version) first.
#
# Order: after ati-platform (farmer-services in ecr.namespaces: Secret ecr-creds; db-proxy; the ingress Gateway),
# Commons (Keycloak, Partner Management) and the farmer registry (the view oan_land_enrichment_candidates), and after
# install/land-api-secrets.sh. The chart checks the Secrets, Services and Gateway on the cluster and stops before
# applying anything if one is missing; its setup Job (pre-install/pre-upgrade hook) runs before any pod starts.
#
#   environments/ati/install/land-api.sh                 # local helm, KUBECONFIG -> oan-cluster
#   REMOTE="ssh <cp-node>" HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati/install/land-api.sh
# DIFF=1 only shows what would change (helm template with the cluster's state | kubectl diff, the setup Job left out),
# nothing is applied. Set KUBECTL like HELM (also used after an upgrade, to restart the pods if their Secret changed).
# Secret values show as ***.
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
KUBECTL=${KUBECTL:-kubectl}
rel=oan-land-api-integration ns=farmer-services
CHECK=1 install/publish-chart.sh land-api
pkg=repository/land-api-$(awk '/^version:/{print $2; exit}' charts/land-api/Chart.yaml).tgz
# values/domain.yaml (the environment's one domain setting) goes first, then this release's values (on stdin); the
# mapping file is the service's mapping.yaml, given as one value.
if [ -n "${REMOTE:-}" ]; then
  $REMOTE "cat > /tmp/land-api.tgz" < "$pkg"; chart=/tmp/land-api.tgz
  $REMOTE "cat > /tmp/ati-domain.yaml" < values/domain.yaml; domain=/tmp/ati-domain.yaml
  $REMOTE "cat > /tmp/land-api-mapping.yaml" < values/land-api-mapping.yaml; mapping=/tmp/land-api-mapping.yaml
else
  chart=$pkg; domain=values/domain.yaml; mapping=values/land-api-mapping.yaml
fi
if [ "${DIFF:-0}" = 1 ]; then
  $HELM template $rel "$chart" -n $ns -f "$domain" -f - --set-file "oan-land-api-integration.mapping=$mapping" \
      --dry-run=server --no-hooks < values/land-api.yaml \
    | $KUBECTL diff -n $ns --server-side --force-conflicts -f - || true   # -n: the service's chart leaves namespace out
  exit 0
fi
# The pods read the Secret as environment variables, which only a restart reloads (the service's chart rolls its pods
# on ConfigMap changes only): if the upgrade changed the Secret (e.g. a new NRLAIS key), restart them.
secret_rv() { $KUBECTL -n $ns get secret oan-land-api-integration -o jsonpath='{.metadata.resourceVersion}' 2>/dev/null || true; }
before=$(secret_rv)
$HELM upgrade --install $rel "$chart" -n $ns -f "$domain" -f - --set-file "oan-land-api-integration.mapping=$mapping" \
  --wait --timeout 15m < values/land-api.yaml
after=$(secret_rv)
if [ -n "$before" ] && [ "$before" != "$after" ]; then
  echo "Secret oan-land-api-integration changed: restarting the pods"
  $KUBECTL -n $ns rollout restart deployment -l app.kubernetes.io/instance=$rel
  $KUBECTL -n $ns rollout status deployment -l app.kubernetes.io/instance=$rel --timeout 10m
fi
$HELM status $rel -n $ns | head -6
