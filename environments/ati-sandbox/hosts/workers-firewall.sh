#!/bin/sh
# Make the firewall (ufw) of ONE VM outside Kubernetes match the oan-cluster worker list, hosts/pg/pgbouncer/clients
# (DB-SETUP.md, "Worker addresses"): sends that list and workers-ufw.sh, runs it there as root.
#
#   environments/ati-sandbox/hosts/workers-firewall.sh <pg|garage> <check|apply> <command that runs a shell command on the VM...>
#   e.g. workers-firewall.sh garage check ssh <admin>@<VM>
# pg:     a PostgreSQL VM: PgBouncer 6432 and the role check 8008 (HAProxy's health check)
# garage: a Garage VM:     S3 3900 and admin/health 3903
# check changes nothing and lists what apply would add and remove. apply removes only rules marked as worker rules
# (comment with "worker") whose address is no longer in the list. On a PostgreSQL VM, PgBouncer's own allow list
# (pgbouncer_hba.conf) comes from the same file: hosts/pg/pgbouncer/apply.sh install. Nothing secret is sent or printed.
set -eu
usage() { sed -n '2,11p' "$0" >&2; exit 2; }
[ $# -ge 3 ] || usage
role=$1 action=$2; shift 2
case $role in
  pg)     ports="6432=PgBouncer, k8s worker|8008=PG role check for HAProxy, k8s worker" ;;
  garage) ports="3900=Garage S3 from oan-cluster worker|3903=Garage health/metrics from oan-cluster worker" ;;
  *) usage ;;
esac
case $action in check|apply) ;; *) usage ;; esac
here=$(cd "$(dirname "$0")" && pwd)
args=$(echo "$ports" | tr '|' '\n' | sed "s/'/'\\\\''/g; s/.*/'&'/" | tr '\n' ' ')
# On the VM: unpack into a new temporary folder, run, then remove exactly those files and the folder.
COPYFILE_DISABLE=1 tar --no-xattrs -cf - -C "$here" workers-ufw.sh -C "$here/pg/pgbouncer" clients \
| "$@" "d=\$(mktemp -d) && tar -xf - -C \"\$d\" && sudo sh \"\$d/workers-ufw.sh\" \"\$d\" $action $args; rc=\$?
  rm -f \"\$d/workers-ufw.sh\" \"\$d/clients\"; rmdir \"\$d\"; exit \$rc"
