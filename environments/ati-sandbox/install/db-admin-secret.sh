#!/bin/sh
# One PostgreSQL server's admin password as Secret db-proxy/<name> (key postgres-password), for the database router's
# setup Job (ati-platform dbRouter.servers.<server>.adminSecret). Once per server, and again if its password changes;
# safe to re-run. The value goes VM -> pipe -> kubectl's standard input: never printed, never in a command line, an
# environment variable or a file outside the cluster.
#
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/db-admin-secret.sh <name> <command that runs a shell command on the server VM...>
# e.g. (the names values/ati-platform.yaml uses):
#   CP="ssh <cp>" environments/ati-sandbox/install/db-admin-secret.sh registry-db-admin ssh <registry primary VM>
#   CP="ssh <cp>" environments/ati-sandbox/install/db-admin-secret.sh commons-db-admin  ssh <commons-db VM>
# The VM keeps the password in /root/.openg2p/postgres-password (DB-SETUP.md). KUBECTL is the kubectl command on the
# CP side (default: RKE2's kubectl with the node's admin kubeconfig).
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
[ $# -ge 2 ] || { echo "usage: CP=... $0 <secret name> <command to reach the server VM...>" >&2; exit 2; }
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=db-proxy name=$1; shift
case $name in *[!a-z0-9-]*|"") echo "secret name: lower-case letters, digits and - only" >&2; exit 2;; esac
by="environments/ati-sandbox/install/db-admin-secret.sh"

"$@" "sudo cat /root/.openg2p/postgres-password | tr -d '\n'" \
  | $CP "v=\$(cat); [ -n \"\$v\" ] || { echo 'no password read from the VM: nothing changed' >&2; exit 1; }
         printf %s \"\$v\" | $KUBECTL -n $NS create secret generic $name --from-file=postgres-password=/dev/stdin \
           --dry-run=client -o yaml | $KUBECTL apply --server-side --field-manager=ati-db-admin-secret -f - >/dev/null; unset v
         $KUBECTL -n $NS annotate --overwrite secret $name \
           field.cattle.io/description='postgres password of a database server, for the database router setup Job (ati-platform dbRouter.servers). Made by $by (not Helm).' >/dev/null
         $KUBECTL -n $NS get secret $name -o go-template='$NS/$name: {{range \$k, \$v := .data}}{{\$k}} {{len \$v}} base64 chars{{end}}{{\"\\n\"}}'"
