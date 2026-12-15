#!/bin/sh
# Create the Secrets in namespace commons that the Commons charts read but do not create (COMMONS.md, step 2).
# Run once before the first install; safe to re-run. No secret value is ever printed, put in a command line, an
# environment variable or a file outside the cluster: values go VM -> pipe -> kubectl on the control plane.
#
#   commons-postgresql       postgres-password = the commons-db VM's postgres superuser password
#                            (/root/.openg2p/postgres-password on the VM). Re-applied on every run, so it follows the VM.
#   commons-websub-encryption encryption-key (16 chars), generated once, NEVER rotated (WebSub encrypts with it).
#   consent-manager-otp-dev  otp-salt (32 chars) generated once; minio-access-key / minio-secret-key empty
#                            (OTP delivery is off on ATI, but the Consent Manager pods require the keys to exist).
#
# Usage (from the repository root):
#   CP="ssh <control-plane node>" DB="ssh <commons-db VM>" environments/ati-sandbox/install/commons-secrets.sh
# CP and DB run a command on those machines (the user must be able to sudo there). KUBECTL is the kubectl command on
# the CP side (default: RKE2's kubectl with the node's admin kubeconfig).
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
: "${DB:?set DB to a command that runs a shell command on the commons-db VM}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
NS=commons
by="environments/ati-sandbox/install/commons-secrets.sh"

echo "== commons-postgresql (from commons-db)"
$DB "sudo cat /root/.openg2p/postgres-password | tr -d '\n'" \
  | $CP "$KUBECTL -n $NS create secret generic commons-postgresql --from-file=postgres-password=/dev/stdin \
           --dry-run=client -o yaml | $KUBECTL apply --server-side --field-manager=ati-commons-secrets -f - >/dev/null"

echo "== commons-websub-encryption (create once)"
$CP "$KUBECTL -n $NS get secret commons-websub-encryption >/dev/null 2>&1 \
  || LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16 \
     | $KUBECTL -n $NS create secret generic commons-websub-encryption --from-file=encryption-key=/dev/stdin >/dev/null"

echo "== consent-manager-otp-dev (create once)"
$CP "$KUBECTL -n $NS get secret consent-manager-otp-dev >/dev/null 2>&1 \
  || LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32 \
     | $KUBECTL -n $NS create secret generic consent-manager-otp-dev --from-file=otp-salt=/dev/stdin \
         --from-literal=minio-access-key= --from-literal=minio-secret-key= >/dev/null"

# Describe them in Rancher, then show key names and value lengths only.
$CP "for s in commons-postgresql commons-websub-encryption consent-manager-otp-dev; do
       $KUBECTL -n $NS annotate --overwrite secret \$s field.cattle.io/description='Made by $by (not Helm). See environments/ati-sandbox/COMMONS.md.' >/dev/null
       echo \"-- \$s\"; $KUBECTL -n $NS get secret \$s -o go-template='{{range \$k, \$v := .data}}   {{\$k}}: {{len \$v}} base64 chars{{\"\\n\"}}{{end}}'
     done"
