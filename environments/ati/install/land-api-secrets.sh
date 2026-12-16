#!/bin/sh
# Secrets in namespace farmer-services that the land-api chart's setup Job reads but does not create (LAND-API.md,
# "Before the install"). Run before the first install and again whenever a source below changes; safe to re-run. No
# secret value is ever printed, put in a command line, an environment variable or a file outside the cluster.
#
#   oan-frappe-common-db           service-db's postgres password (key password), read on the service-db VM by
#                                  install/frappe-db-secret.sh: the Job makes the service's login and database there
#   copies of <namespace>/<name>:
#     db-proxy/registry-db-admin           the registry primary's postgres password: the read-only login on the land view
#     commons/commons-keycloak             Keycloak's admin password: client nrlais-reader
#     commons/commons-services-staff-portal  the staff-portal service account: partner nrlais-land-partner in
#                                          Partner Management (as the registry's Partner API uses it)
#
# Usage (from the repository root):
#   CP="ssh <control-plane node>" environments/ati/install/land-api-secrets.sh <command that runs a shell command on the service-db VM...>
#   CP="ssh <control-plane node>" environments/ati/install/land-api-secrets.sh        # the copies only (service-db's done before)
# CP runs a command on that node (the user must be able to sudo there). KUBECTL is the kubectl command on the CP side
# (default: RKE2's kubectl with the node's admin kubeconfig). The namespace must exist (created in Rancher).
set -eu
cd "$(dirname "$0")/.."
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=farmer-services
COPIES="db-proxy/registry-db-admin commons/commons-keycloak commons/commons-services-staff-portal"
by="environments/ati/install/land-api-secrets.sh"

$CP "$KUBECTL get namespace $NS >/dev/null" || { echo "namespace $NS does not exist: create it in Rancher first" >&2; exit 1; }

if [ $# -gt 0 ]; then
  echo "== oan-frappe-common-db (service-db's postgres password, from the VM)"
  CP="$CP" KUBECTL="$KUBECTL" install/frappe-db-secret.sh "$NS" "$@"
  $CP "$KUBECTL -n $NS annotate --overwrite secret oan-frappe-common-db \
         field.cattle.io/description='postgres password of service-db (oan-service-db-01), for the land-api setup Job (its database and login). Made by $by via install/frappe-db-secret.sh (not Helm).' >/dev/null"
fi

for c in $COPIES; do
  src=${c%/*} s=${c#*/}
  echo "== $s (copy of $c)"
  # The copy is written on the control plane straight from the source Secret (type and data only).
  $CP "$KUBECTL -n $src get secret $s -o go-template='apiVersion: v1
kind: Secret
metadata:
  name: {{.metadata.name}}
  namespace: $NS
type: {{or .type \"Opaque\"}}
data:
{{range \$k, \$v := .data}}  {{\$k}}: \"{{\$v}}\"
{{end}}' | $KUBECTL apply --server-side --field-manager=ati-land-api-secrets -f - >/dev/null"
  $CP "$KUBECTL -n $NS annotate --overwrite secret $s \
         field.cattle.io/description='Copy of $c for the land-api setup Job, made by $by (not Helm): re-run it when the source changes. See environments/ati/LAND-API.md.' >/dev/null"
done

# Key names and value lengths only.
names="oan-frappe-common-db"; for c in $COPIES; do names="$names ${c#*/}"; done
$CP "for s in $names; do
       echo \"-- \$s\"; $KUBECTL -n $NS get secret \$s -o go-template='{{range \$k, \$v := .data}}   {{\$k}}: {{len \$v}} base64 chars{{\"\\n\"}}{{end}}' 2>&1 | sed 's/^Error.*/   missing/'
     done"
