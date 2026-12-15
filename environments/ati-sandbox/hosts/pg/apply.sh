#!/bin/sh
# Set up PostgreSQL on ONE ATI database VM (DB-SETUP.md): sends install.sh with that server's settings and the shared
# files (servers, disks.sh, scram-verifier.py, the role check, pgbouncer/clients) and runs install.sh there as root.
# PgBouncer comes next, the same way: hosts/pg/pgbouncer/apply.sh install <same command> (PGBOUNCER.md).
#
#   environments/ati-sandbox/hosts/pg/apply.sh <server> <action> <command that runs a shell command on the VM...>
#   e.g. apply.sh service-db check ssh <admin>@<VM>
# <server>: a name in `servers`. Actions: check (changes nothing), install. RESTART=1 lets install restart PostgreSQL
# when a (restart) setting changed. The command must accept the remote shell code as its last argument (as ssh does)
# and the user it logs in as must be able to sudo. Nothing secret is sent or printed.
set -eu
usage() { sed -n '2,11p' "$0" >&2; exit 2; }
[ $# -ge 3 ] || usage
server=$1 action=$2; shift 2
case $server in ''|*[!a-z0-9-]*) usage ;; esac
case $action in check|install) ;; *) usage ;; esac
here=$(cd "$(dirname "$0")" && pwd)
files="install.sh servers disks.sh 50-openg2p-$server.conf 60-openg2p-postgresql-$server.conf scram-verifier.py pg-role-check.py pg-role-check.service"
for f in $files; do [ -f "$here/$f" ] || { echo "missing $here/$f" >&2; exit 1; }; done
case ${RESTART:-0} in 0|1) ;; *) echo "RESTART must be 0 or 1" >&2; exit 2 ;; esac
# On the VM: unpack into a new temporary folder, run, then remove exactly those files and the folder.
COPYFILE_DISABLE=1 tar --no-xattrs -cf - -C "$here" $files -C "$here/pgbouncer" clients \
| "$@" "d=\$(mktemp -d) && tar -xf - -C \"\$d\" && sudo env RESTART=${RESTART:-0} sh \"\$d/install.sh\" \"\$d\" $server $action; rc=\$?
  for f in $files clients; do rm -f \"\$d/\$f\"; done; rmdir \"\$d\"; exit \$rc"
