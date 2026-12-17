#!/bin/sh
# Starter Secret farmer-services/oan-pula-integration for the Pula integration (PULA.md): the service's own database
# password and DATABASE_URL, and the API key Pula sends. With only these the service starts, answers /mavuno/health with
# registry "not configured" and refuses imports. The registry keys (MAVUNO_GEN2_CLIENT_SECRET,
# MAVUNO_GEN2_REGISTRY_DATABASE_URL, MAVUNO_GEN2_SIGNING_PRIVATE_KEY_PEM) are added later (PULA.md, step 6).
#
# Does nothing if the Secret exists, so it is safe to re-run and never replaces a password the database already has.
# The values are made on the control plane and never printed, put in a command line or written outside the cluster.
#
#   CP="ssh <control-plane node>" environments/ati/install/pula-secrets.sh
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=farmer-services
SECRET=oan-pula-integration
RELEASE=oan-pula-integration

$CP "$KUBECTL get namespace $NS -o name" >/dev/null || {
  echo "namespace $NS is missing: ATI creates it in Rancher first (PULA.md, step 1)" >&2; exit 1; }
if $CP "$KUBECTL -n $NS get secret $SECRET -o name" >/dev/null 2>&1; then
  echo "$NS/$SECRET exists, unchanged"; exit 0
fi
$CP "set -eu; umask 077; d=\$(mktemp -d); trap 'rm -rf \"\$d\"' EXIT
r() { head -c 24 /dev/urandom | od -An -tx1 | tr -d '[:space:]'; }
p=\$(r); printf '%s' \"\$p\" > \"\$d/POSTGRES_PASSWORD\"
printf 'postgresql://mavuno:%s@$RELEASE-postgres:5432/mavuno_import' \"\$p\" > \"\$d/DATABASE_URL\"
r > \"\$d/MAVUNO_API_KEY\"
$KUBECTL -n $NS create secret generic $SECRET --from-file=\"\$d/POSTGRES_PASSWORD\" \
  --from-file=\"\$d/DATABASE_URL\" --from-file=\"\$d/MAVUNO_API_KEY\" >/dev/null"
echo "$NS/$SECRET created (POSTGRES_PASSWORD, DATABASE_URL, MAVUNO_API_KEY)"
