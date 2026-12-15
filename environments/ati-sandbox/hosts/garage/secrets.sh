#!/bin/sh
# Garage secrets for the ATI cluster (GARAGE.md step 3). Run as root on a Garage VM. Nothing is ever printed.
#   sh secrets.sh generate   on garage-1: create rpc_secret (32 bytes hex), admin_token, metrics_token if missing
#   sh secrets.sh export     on garage-1: write a tar of the three files to stdout (pipe it straight into `import`)
#   sh secrets.sh import     on garage-2..4: read that tar from stdin into /etc/garage
# e.g. from the admin host: ssh garage-1 'sudo sh secrets.sh export' | ssh garage-2 'sudo sh secrets.sh import'
set -eu
D=/etc/garage
fix() { chown garage:garage "$D"/rpc_secret "$D"/admin_token "$D"/metrics_token; chmod 600 "$D"/rpc_secret "$D"/admin_token "$D"/metrics_token; }
case "$1" in
  generate)
    umask 077
    [ -s $D/rpc_secret ]    || openssl rand -hex 32 > $D/rpc_secret
    [ -s $D/admin_token ]   || openssl rand -base64 32 | tr -d '\n' > $D/admin_token
    [ -s $D/metrics_token ] || openssl rand -base64 32 | tr -d '\n' > $D/metrics_token
    fix; echo "secrets present: $(ls $D | tr '\n' ' ')";;
  export) tar -C $D -cf - rpc_secret admin_token metrics_token;;
  import) umask 077; tar -C $D -xf -; fix; echo "secrets present: $(ls $D | tr '\n' ' ')";;
  *) echo "usage: $0 generate|export|import"; exit 2;;
esac
