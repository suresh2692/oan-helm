#!/bin/sh
# The Garage UI's admin token (GARAGE-UI.md): a Garage admin API token limited to the read functions in SCOPE, created
# on a Garage VM and written straight into Secret infra/garage-ui-admin-token (key `token`), which the garage-ui
# release mounts. The token goes VM -> pipe -> kubectl's standard input: never printed, never in a command line, an
# environment variable or a file outside the cluster. Garage keeps only its hash.
#
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/garage-ui-token.sh <command that runs a shell command on a Garage VM...>
# e.g.
#   CP="ssh <cp>" environments/ati-sandbox/install/garage-ui-token.sh ssh <garage-1>
#
# Nothing happens when the Secret already exists. ROTATE=1 makes a new token, replaces the Secret, restarts the UI and
# deletes the UI's older tokens in Garage (any Garage VM sees every token). Run it after ati-platform (namespace
# infra) and before the first install of the garage-ui chart, which refuses to install while the Secret is missing.
#
# SCOPE: what garage-ui v0.14.0 calls for a read-only view (cluster and node status, bucket list and details, key list).
# GetKeyInfo is in it because v0.14.0 reads objects with a bucket's own S3 key, which it fetches through the admin API;
# the UI's own permissions (values accessControl of the garage-ui chart) keep users to listing and reading. With garage-ui 0.15.0 (a
# read-only S3 key of its own) drop GetKeyInfo here and run with ROTATE=1. Nothing in SCOPE can change the layout,
# buckets, keys or tokens.
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
[ $# -ge 1 ] || { echo "usage: CP=... $0 <command to reach a Garage VM...>" >&2; exit 2; }
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
GARAGE="sudo garage -c /etc/garage.toml"
NS=infra
SECRET=garage-ui-admin-token
DEPLOY=garage-ui
PREFIX=garage-ui
SCOPE=GetClusterHealth,GetClusterStatus,GetClusterStatistics,GetNodeInfo,GetNodeStatistics,ListBuckets,GetBucketInfo,ListKeys,GetKeyInfo
by="environments/ati-sandbox/install/garage-ui-token.sh"

if $CP "$KUBECTL -n $NS get secret $SECRET >/dev/null 2>&1"; then
  if [ "${ROTATE:-0}" != 1 ]; then
    echo "Secret $NS/$SECRET exists: nothing to do (ROTATE=1 replaces the token)"
    exit 0
  fi
fi
$CP "$KUBECTL get namespace $NS >/dev/null" || { echo "namespace $NS does not exist: install ati-platform first" >&2; exit 1; }

name=$PREFIX-$(date -u +%Y%m%d%H%M%S)
echo "== new token $name (scope $SCOPE)"
"$@" "$GARAGE admin-token create --scope $SCOPE --quiet $name" \
  | $CP "v=\$(cat); [ \${#v} -ge 32 ] || { echo 'no token read from the VM: nothing changed' >&2; exit 1; }
         printf %s \"\$v\" | $KUBECTL -n $NS create secret generic $SECRET --from-file=token=/dev/stdin \
           --dry-run=client -o yaml | $KUBECTL apply --server-side --field-manager=ati-garage-ui-token -f - >/dev/null; unset v
         $KUBECTL -n $NS label --overwrite secret $SECRET app.kubernetes.io/name=garage-ui >/dev/null
         $KUBECTL -n $NS annotate --overwrite secret $SECRET \
           field.cattle.io/description='Garage admin token $name for the Garage UI, limited to read functions. Made by $by (not Helm); ROTATE=1 replaces it.' >/dev/null
         $KUBECTL -n $NS get secret $SECRET -o go-template='$NS/$SECRET: {{range \$k, \$v := .data}}{{\$k}} {{len \$v}} base64 chars{{end}}{{\"\\n\"}}'" \
  || { echo "failed: removing the new token $name from Garage" >&2; "$@" "$GARAGE admin-token delete --yes $name" >/dev/null 2>&1 || true; exit 1; }

# The UI reads the token when it starts.
if $CP "$KUBECTL -n $NS get deployment $DEPLOY >/dev/null 2>&1"; then
  echo "== restarting $NS/$DEPLOY"
  $CP "$KUBECTL -n $NS rollout restart deployment $DEPLOY >/dev/null && $KUBECTL -n $NS rollout status deployment $DEPLOY --timeout=180s"
fi

# Older UI tokens: the Secret no longer holds them.
old=$("$@" "$GARAGE admin-token list" | awk -v p="$PREFIX-" -v n="$name" '{for (i = 1; i <= NF; i++) if (index($i, p) == 1 && $i != n) print $i}' | sort -u)
for t in $old; do
  echo "== deleting older token $t"
  "$@" "$GARAGE admin-token delete --yes $t" >/dev/null
done
echo "== Garage: tokens of the UI"
"$@" "$GARAGE admin-token list" | awk -v p="$PREFIX-" 'NR == 1 || index($0, p)'
