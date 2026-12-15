#!/bin/sh
# Secrets in namespace live that the livestock-registry chart reads but does not create (the same set as farmer's,
# FARMER.md "Secrets"; commons-novu is optional and not copied). Run before the first install and again whenever one of the Commons Secrets below changes; safe to re-run. No secret value
# is ever printed, put in a command line, an environment variable or a file outside the cluster.
#
#   registry-db-admin   copy of db-proxy/registry-db-admin (the registry primary's postgres password, made by
#                       install/db-admin-secret.sh), for the two database-creation jobs (livestock_registry,
#                       livestock_registry_idgenerator).
#   copies of commons/<name>:
#     commons-keycloak               keycloak-init: creates the livestock client in Keycloak (admin password)
#     master-data-db-user            db-seed: writes the livestock geo widgets into master_data; the reporting jobs
#                                    read master_data with it (values/livestock.yaml, reporting.masterData)
#     awe-db-user                    db-seed: registers the livestock callback in awe; sanity
#     commons-services-staff-portal  the livestock APIs' service-account client secret (master data, partner management)
#     audit-manager, consent-manager sanity checks
#
# Usage (from the repository root):
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/livestock-secrets.sh
#   CP="sh -c" KUBECTL=kubectl environments/ati-sandbox/install/livestock-secrets.sh    # local kubectl, KUBECONFIG -> oan-cluster
# CP runs a command on that node (the user must be able to sudo there). KUBECTL is the kubectl command on the CP side
# (default: RKE2's kubectl with the node's admin kubeconfig). Every copy is re-applied on every run, so it follows its
# source.
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=live
# <source namespace>/<name>, copied to live/<name>
COPIES="db-proxy/registry-db-admin commons/commons-keycloak commons/master-data-db-user commons/awe-db-user
        commons/commons-services-staff-portal commons/audit-manager commons/consent-manager"
by="environments/ati-sandbox/install/livestock-secrets.sh"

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
{{end}}' | $KUBECTL apply --server-side --field-manager=ati-livestock-secrets -f - >/dev/null"
  # Describe it in Rancher.
  $CP "$KUBECTL -n $NS annotate --overwrite secret $s \
         field.cattle.io/description='Copy of $c, made by $by (not Helm): re-run it when the source changes. See environments/ati-sandbox/values/livestock.yaml.' >/dev/null"
done

# Alias commons-services-awe -> commons/commons-services-awe: the registry chart's db-seed hook waits for
# http://commons-services-awe:80/v1/awe/health (a hard-coded short name; STAGING-TO-ATI-CONFIG.md §5.7). The DA chart
# makes its own (commonsServiceAliases); this one has no such setting.
echo "== Service commons-services-awe (alias of commons/commons-services-awe)"
printf '%s\n' 'apiVersion: v1' 'kind: Service' 'metadata:' '  name: commons-services-awe' "  namespace: $NS" \
  '  annotations:' "    field.cattle.io/description: 'Alias of commons/commons-services-awe for the db-seed hook, made by $by (not Helm).'" \
  'spec:' '  type: ExternalName' '  externalName: commons-services-awe.commons.svc.cluster.local' \
  | $CP "$KUBECTL apply --server-side --field-manager=ati-livestock-secrets -f - >/dev/null"

# Key names and value lengths only.
names=$(for c in $COPIES; do printf '%s ' "${c#*/}"; done)
$CP "for s in $names; do
       echo \"-- \$s\"; $KUBECTL -n $NS get secret \$s -o go-template='{{range \$k, \$v := .data}}   {{\$k}}: {{len \$v}} base64 chars{{\"\\n\"}}{{end}}'
     done"
