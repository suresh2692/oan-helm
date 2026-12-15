#!/bin/sh
# Apply PgBouncer's files to ONE PostgreSQL VM (PGBOUNCER.md): sends this folder's files and the role check
# (hosts/pg/pg-role-check.py, .service) and runs install.sh there as root. The same files go to every PostgreSQL VM.
#
#   environments/ati-sandbox/hosts/pg/pgbouncer/apply.sh <action> <command that runs a shell command on the VM...>
#   e.g. apply.sh install ssh <admin>@<VM>
# Actions: install, status, close-direct, open-direct (install.sh says what each does). The command must accept the
# remote shell code as its last argument (as ssh does) and the user it logs in as must be able to sudo.
# Nothing secret is sent or printed.
set -eu
usage() { sed -n '2,10p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
action=$1; shift
case $action in install|status|close-direct|open-direct) ;; *) usage ;; esac
here=$(cd "$(dirname "$0")" && pwd)
files="install.sh pgbouncer.ini pgbouncer_hba.conf clients pgbouncer.service.conf"
roles="pg-role-check.py pg-role-check.service"
# On the VM: unpack into a new temporary folder, run, then remove exactly those files and the folder.
COPYFILE_DISABLE=1 tar --no-xattrs -cf - -C "$here" $files -C "$here/.." $roles \
| "$@" "d=\$(mktemp -d) && tar -xf - -C \"\$d\" && sudo sh \"\$d/install.sh\" \"\$d\" $action; rc=\$?
  for f in $files $roles; do rm -f \"\$d/\$f\"; done; rmdir \"\$d\"; exit \$rc"
