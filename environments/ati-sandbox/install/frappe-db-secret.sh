#!/bin/sh
# service-db's postgres password as Secret <namespace>/oan-frappe-common-db (key `password`), for a Frappe app's
# create-site Job (frappe.dbExistingSecret in values/oan-farmer-app-service.yaml, values/oan-a2c-service.yaml). Once per
# namespace, and again if the password changes; safe to re-run. The value goes VM -> pipe -> kubectl's standard input:
# never printed, never in a command line, an environment variable or a file outside the cluster.
#
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/frappe-db-secret.sh <namespace> <command that runs a shell command on the service-db VM...>
# e.g.
#   CP="ssh <cp>" environments/ati-sandbox/install/frappe-db-secret.sh farmer-app ssh <service-db VM>
# The VM keeps the password in /root/.openg2p/postgres-password (DB-SETUP.md). KUBECTL is the kubectl command on the
# CP side (default: RKE2's kubectl with the node's admin kubeconfig). The namespace must exist (created in Rancher).
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
[ $# -ge 2 ] || { echo "usage: CP=... $0 <namespace> <command to reach the service-db VM...>" >&2; exit 2; }
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
ns=$1; shift
case $ns in *[!a-z0-9-]*|"") echo "namespace: lower-case letters, digits and - only" >&2; exit 2;; esac
name=oan-frappe-common-db
by="environments/ati-sandbox/install/frappe-db-secret.sh"

$CP "$KUBECTL get namespace $ns >/dev/null" || { echo "namespace $ns does not exist: create it in Rancher first" >&2; exit 1; }
"$@" "sudo cat /root/.openg2p/postgres-password | tr -d '\n'" \
  | $CP "v=\$(cat); [ -n \"\$v\" ] || { echo 'no password read from the VM: nothing changed' >&2; exit 1; }
         printf %s \"\$v\" | $KUBECTL -n $ns create secret generic $name --from-file=password=/dev/stdin \
           --dry-run=client -o yaml | $KUBECTL apply --server-side --field-manager=ati-frappe-db-secret -f - >/dev/null; unset v
         $KUBECTL -n $ns annotate --overwrite secret $name \
           field.cattle.io/description='postgres password of service-db (oan-service-db-01), for the Frappe create-site Job. Made by $by (not Helm).' >/dev/null
         $KUBECTL -n $ns get secret $name -o go-template='$ns/$name: {{range \$k, \$v := .data}}{{\$k}} {{len \$v}} base64 chars{{end}}{{\"\\n\"}}'"
