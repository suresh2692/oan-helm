#!/bin/sh
# Put the web certificate into the Secret the Traefik Ingress uses: <ingress.namespace>/<ingress.tlsSecretName> from
# values/ati-platform.yaml (namespace: chart default istio-system), for *.<global.baseDomain> (values/domain.yaml).
# Run it again to renew or replace the certificate: it updates the Secret in place and Traefik picks it up by itself.
#
#   SRC="ssh <host with the files>" CERT=<path there> KEY=<path there> CP="ssh <control-plane node>" \
#     environments/ati-sandbox/install/tls-secret.sh
# CHECK=1: the checks only, the Secret is not changed.
#
# The certificate and key are read on SRC, streamed to CP and turned into the Secret there, in memory (/dev/shm, root
# only, deleted at the end); they are never written on this machine, put in a command line, or printed. Only public
# details are printed: names, issuer, expiry, fingerprint.
#
# The certificate file as delivered is fine: Windows line endings are removed and the certificates are put in the order
# clients need (the server certificate, then its issuer, then that one's issuer ...), leaving out a self-signed root
# (clients have their own). Checks, each stops the script: the key has no passphrase and matches a certificate in the
# file; not expired; the chain verifies against the node's public CAs; and the certificate covers
# keycloak<suffix>.<domain> (values/domain.yaml: every OAN name is one label under the domain, so *.<domain> covers
# them all; a wildcard covers one label only).
# NAME_MISMATCH_OK=1 installs a certificate that fails only that last check (browsers and pods will refuse it).
#
# After the first run: ati-platform must name the Secret (ingress.tlsSecretName, then install/ati-platform.sh).
set -eu
: "${SRC:?set SRC to a command that runs a shell command on the host holding the certificate files}"
: "${CERT:?set CERT to the certificate file on SRC (server certificate + chain, PEM)}"
: "${KEY:?set KEY to the private key file on SRC (PEM, no passphrase)}"
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
cd "$(dirname "$0")/.."

domain=$(awk '/^ *baseDomain:/{print $2; exit}' values/domain.yaml)
suffix=$(awk '/^ *hostSuffix:/{v=$2; gsub(/"/, "", v); print v; exit}' values/domain.yaml)
ingress_value() { # key file: <key> inside the top-level ingress: block
  awk -v k="$1" '/^ingress:/{i=1; next} i && /^[^ #]/{i=0} i && $1==k":"{v=$2; gsub(/"/,"",v); print v; exit}' "$2"
}
name=$(ingress_value tlsSecretName values/ati-platform.yaml)
ns=$(ingress_value namespace values/ati-platform.yaml)
[ -n "$ns" ] || ns=$(ingress_value namespace charts/ati-platform/values.yaml)
[ -n "$domain" ] || { echo "global.baseDomain not found in values/domain.yaml" >&2; exit 1; }
[ -n "$name" ] || { echo "set ingress.tlsSecretName in values/ati-platform.yaml first" >&2; exit 1; }
echo "Secret $ns/$name for *.$domain"

# Runs on CP as root. Arguments: namespace name domain check mismatch_ok suffix. Input: two lines, base64 of the
# certificate file and of the key file.
remote='set -eu
ns=$1 name=$2 domain=$3 check=$4 mismatch_ok=$5 suffix=$6
K="/var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
CAS=/etc/ssl/certs/ca-certificates.crt
umask 077
d=$(mktemp -d /dev/shm/tls-secret.XXXXXX)
cleanup() { for f in in.crt key.pem tls.crt rest.pem "$d"/c*.pem; do rm -f "$d/${f##*/}"; done; rmdir "$d"; }
trap cleanup EXIT
fail() { echo "STOP: $*" >&2; exit 1; }
IFS= read -r c || true; IFS= read -r k || true
[ -n "$c" ] && [ -n "$k" ] || fail "nothing received from SRC (check CERT and KEY)"
printf "%s" "$c" | base64 -d | tr -d "\r" > "$d/in.crt"
printf "%s" "$k" | base64 -d | tr -d "\r" > "$d/key.pem"
unset c k
openssl pkey -in "$d/key.pem" -passin pass: -noout 2>/dev/null || fail "KEY is not a private key without a passphrase"
awk -v d="$d" "/-----BEGIN CERTIFICATE-----/{n++; on=1} on{print > (d \"/c\" n \".pem\")} /-----END CERTIFICATE-----/{on=0}" "$d/in.crt"
ls "$d"/c*.pem >/dev/null 2>&1 || fail "CERT holds no certificate"
sha() { openssl sha256 | sed "s/.*= *//"; }
kp=$(openssl pkey -in "$d/key.pem" -passin pass: -pubout | sha)
leaf=""
for f in "$d"/c*.pem; do [ "$(openssl x509 -in "$f" -pubkey -noout | sha)" = "$kp" ] && leaf=$f; done
[ -n "$leaf" ] || fail "no certificate in CERT matches KEY"
sh_() { openssl x509 -in "$1" -noout -subject_hash; }
ih_() { openssl x509 -in "$1" -noout -issuer_hash; }
subj() { openssl x509 -in "$1" -noout -subject -nameopt RFC2253 | sed "s/^subject=//" | tr -d "\""; }
cp "$leaf" "$d/tls.crt"; : > "$d/rest.pem"
cur=$leaf; order="$(subj "$leaf")"; root=""; i=0
while [ $i -lt 10 ]; do
  i=$((i+1)); [ "$(ih_ "$cur")" = "$(sh_ "$cur")" ] && break
  next=""
  for f in "$d"/c*.pem; do
    [ "$f" = "$cur" ] || [ "$(sh_ "$f")" != "$(ih_ "$cur")" ] && continue
    if [ "$(sh_ "$f")" = "$(ih_ "$f")" ]; then root=$f; continue; fi
    next=$f; break
  done
  [ -n "$next" ] || break
  cat "$next" >> "$d/tls.crt"; cat "$next" >> "$d/rest.pem"; cur=$next; order="$order  <-  $(subj "$next")"
done
echo "certificate: $(subj "$leaf")"
echo "  names:   $(openssl x509 -in "$leaf" -noout -ext subjectAltName | tail -n +2 | tr -d " " | tr "\n" " ")"
echo "  issuer:  $(openssl x509 -in "$leaf" -noout -issuer -nameopt RFC2253 | sed "s/^issuer=//")"
echo "  valid:   $(openssl x509 -in "$leaf" -noout -startdate | cut -d= -f2) to $(openssl x509 -in "$leaf" -noout -enddate | cut -d= -f2)"
echo "  sha256:  $(openssl x509 -in "$leaf" -noout -fingerprint -sha256 | cut -d= -f2)"
echo "  sent to clients: $order"
[ -z "$root" ] || echo "  left out (self-signed root, clients have it): $(subj "$root")"
echo "  certificates in the file: $(ls "$d"/c*.pem | wc -l), in the Secret: $(grep -c "BEGIN CERTIFICATE" "$d/tls.crt")"
openssl x509 -in "$leaf" -noout -checkend 0 >/dev/null || fail "the certificate has expired"
openssl x509 -in "$leaf" -noout -checkend 2592000 >/dev/null || echo "WARNING: the certificate expires within 30 days"
if [ -s "$d/rest.pem" ]; then v=$(openssl verify -CAfile $CAS -untrusted "$d/rest.pem" "$leaf" 2>&1 | tail -1)
else v=$(openssl verify -CAfile $CAS "$leaf" 2>&1 | tail -1); fi
case $v in *": OK") echo "check: chain verifies against the node public CAs";; *) fail "the chain does not verify: $v";; esac
host=${prefix:-}keycloak$suffix.$domain
if openssl x509 -in "$leaf" -noout -checkhost "$host" | grep -q "does match"; then
  echo "check: covers $host (and every <name>$suffix.$domain)"
else
  msg="the certificate does not cover $host or any other <name>.$domain, so browsers and the pods HTTPS clients will refuse it (a wildcard covers one label only: *.$domain is needed)."
  [ "$mismatch_ok" = 1 ] || fail "$msg Set NAME_MISMATCH_OK=1 to install it anyway."
  echo "WARNING: $msg Installing it anyway (NAME_MISMATCH_OK=1)."
fi
[ "$check" != 1 ] || { echo "CHECK=1: Secret $ns/$name not changed"; exit 0; }
fp() { openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2; }
before=$($K -n "$ns" get secret "$name" -o "jsonpath={.data.tls\.crt}" 2>/dev/null | base64 -d 2>/dev/null | fp || true)
desc="Web certificate for *.$domain (Traefik Ingress, ati-platform ingress.tlsSecretName). $(subj "$leaf"), issuer $(openssl x509 -in "$leaf" -noout -issuer -nameopt RFC2253 | sed "s/^issuer=//;s/,.*//" | tr -d "\""), expires $(openssl x509 -in "$leaf" -noout -enddate | cut -d= -f2). Set by environments/ati-sandbox/install/tls-secret.sh; run it again to renew, never edit here."
printf "apiVersion: v1\nkind: Secret\ntype: kubernetes.io/tls\nmetadata:\n  name: %s\n  namespace: %s\n  labels:\n    app.kubernetes.io/managed-by: tls-secret.sh\n  annotations:\n    field.cattle.io/description: \"%s\"\ndata:\n  tls.crt: %s\n  tls.key: %s\n" \
  "$name" "$ns" "$desc" "$(base64 -w0 < "$d/tls.crt")" "$(base64 -w0 < "$d/key.pem")" \
  | $K apply --server-side --force-conflicts --field-manager=tls-secret.sh -f - >/dev/null
after=$($K -n "$ns" get secret "$name" -o "jsonpath={.data.tls\.crt}" | base64 -d | fp)
[ "$after" = "$(fp < "$leaf")" ] || fail "the Secret does not hold the new certificate"
if [ -z "$before" ]; then echo "Secret $ns/$name: created"
elif [ "$before" = "$after" ]; then echo "Secret $ns/$name: same certificate as before (refreshed)"
else echo "Secret $ns/$name: replaced (was sha256 $before)"; fi
used=$($K -n "$ns" get ingress -o "jsonpath={range .items[*]}{.metadata.name}={.spec.tls[*].secretName} {end}")
case " $used" in *"=$name "*) echo "in use by Ingress: ${used% }";;
  *) echo "no Ingress in $ns uses it yet: set ingress.tlsSecretName: $name and run install/ati-platform.sh";; esac'

q=$(printf '%s\n' "$remote" | sed "s/'/'\\\\''/g")
$SRC "base64 -w0 < '$CERT' && echo && base64 -w0 < '$KEY' && echo" \
  | $CP "sudo sh -c '$q' tls-secret '$ns' '$name' '$domain' '${CHECK:-0}' '${NAME_MISMATCH_OK:-0}' '$suffix'"
