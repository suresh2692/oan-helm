#!/bin/sh
# Secrets in namespace da-registry that the da-registry chart reads but does not create (the same set as farmer's,
# FARMER.md "Secrets"; commons-novu is optional and not copied). Run before the first install and again whenever one of the Commons Secrets below changes; safe to re-run. No secret value
# is ever printed, put in a command line, an environment variable or a file outside the cluster.
#
#   registry-db-admin   copy of db-proxy/registry-db-admin (the registry primary's postgres password, made by
#                       install/db-admin-secret.sh), for the two database-creation jobs (da_registry,
#                       da_registry_idgenerator).
#   copies of commons/<name>:
#     commons-keycloak               keycloak-init: creates the DA client in Keycloak (admin password)
#     master-data-db-user            db-seed: writes the DA seed data into master_data; DA celery
#                                    reads master_data with it (values/da.yaml, global.masterDataDBSecret)
#     awe-db-user                    db-seed: registers the DA callback in awe; sanity
#     commons-services-staff-portal  the DA APIs' service-account client secret (master data, partner management)
#     audit-manager, consent-manager sanity checks
#   da-keycloak-users   initial-password: the first password of the Keycloak account DA celery makes for each approved
#                       person (DA_KEYCLOAK_INITIAL_PASSWORD). Generated once (20 random letters and digits) and then
#                       kept; read it with kubectl when it has to be handed over.
#
# Usage (from the repository root):
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/da-secrets.sh
#   CP="sh -c" KUBECTL=kubectl environments/ati-sandbox/install/da-secrets.sh    # local kubectl, KUBECONFIG -> oan-cluster
# CP runs a command on that node (the user must be able to sudo there). KUBECTL is the kubectl command on the CP side
# (default: RKE2's kubectl with the node's admin kubeconfig). Every copy is re-applied on every run, so it follows its
# source.
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=da-registry
# <source namespace>/<name>, copied to da-registry/<name>
COPIES="db-proxy/registry-db-admin commons/commons-keycloak commons/master-data-db-user commons/awe-db-user
        commons/commons-services-staff-portal commons/audit-manager commons/consent-manager"
by="environments/ati-sandbox/install/da-secrets.sh"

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
{{end}}' | $KUBECTL apply --server-side --field-manager=ati-da-secrets -f - >/dev/null"
  # Describe it in Rancher.
  $CP "$KUBECTL -n $NS annotate --overwrite secret $s \
         field.cattle.io/description='Copy of $c, made by $by (not Helm): re-run it when the source changes. See environments/ati-sandbox/values/da.yaml.' >/dev/null"
done

echo "== da-keycloak-users (generated once)"
# The value goes from /dev/urandom to kubectl on stdin: never on a command line.
$CP "$KUBECTL -n $NS get secret da-keycloak-users >/dev/null 2>&1 || {
       LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 20 |
         $KUBECTL -n $NS create secret generic da-keycloak-users --from-file=initial-password=/dev/stdin >/dev/null
       $KUBECTL -n $NS annotate secret da-keycloak-users \
         field.cattle.io/description='First password of the Keycloak accounts DA makes for approved people. Generated once by $by (not Helm).' >/dev/null
     }"

# Key names and value lengths only.
names="$(for c in $COPIES; do printf '%s ' "${c#*/}"; done)da-keycloak-users"
$CP "for s in $names; do
       echo \"-- \$s\"; $KUBECTL -n $NS get secret \$s -o go-template='{{range \$k, \$v := .data}}   {{\$k}}: {{len \$v}} base64 chars{{\"\\n\"}}{{end}}'
     done"
