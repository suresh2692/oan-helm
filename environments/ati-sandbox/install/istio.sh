#!/bin/sh
# Install or upgrade Istio on the ATI cluster (oan-cluster) with plain Helm. No controller owns these releases; Rancher
# lists them under Installed Apps (namespace istio-system). Pinned version: nothing changes unless this is re-run.
#
# Usage (from the repository root, KUBECONFIG pointing at oan-cluster):
#   environments/ati-sandbox/install/istio.sh                         # all three releases, in order
#   environments/ati-sandbox/install/istio.sh istio-ingressgateway    # only the named release(s)
# Helm can also run elsewhere (e.g. on a control-plane node): values are read from stdin, so set HELM to the full
# command, e.g.  HELM="ssh <cp-node> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati-sandbox/install/istio.sh
set -eu
cd "$(dirname "$0")/.."
HELM=${HELM:-helm}
VERSION=1.31.4
REPO=https://blob.istio.io/istio-release/charts
for spec in istio-base:base istiod:istiod istio-ingressgateway:gateway; do
  release=${spec%%:*}; chart=${spec#*:}
  if [ $# -gt 0 ]; then case " $* " in *" $release "*) ;; *) continue ;; esac; fi
  echo "== $release ($chart $VERSION)"
  $HELM upgrade --install "$release" "$chart" --repo "$REPO" --version "$VERSION" -n istio-system --create-namespace \
    -f - --wait --timeout 10m < "values/istio/$release.yaml"
done
$HELM list -n istio-system
