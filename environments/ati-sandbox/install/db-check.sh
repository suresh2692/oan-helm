#!/bin/sh
# Check the database paths from inside the cluster, read-only (PGBOUNCER.md, FARMER.md). A one-off pod signs in with
# the apps' own database users (passwords from their Secrets, as environment variables of the pod only) through:
#   - commons/commons-postgresql (what Commons uses): HAProxy -> PgBouncer on commons-db -> PostgreSQL, 5432 and 5433;
#   - db-proxy/db-router (what the registries' db-seed etc. use): router -> HAProxy -> PgBouncer -> PostgreSQL;
# and prints, for each: the user and database, the PostgreSQL server it reached (its cluster_name: registry-db-pri,
# registry-db-rep or commons-db) and the address PostgreSQL sees the connection from (127.0.0.1 = through the VM's
# PgBouncer; a worker's address = straight to PostgreSQL). Then the pod is deleted.
#
#   CP="ssh <control-plane node>" environments/ati-sandbox/install/db-check.sh
# ROUTER=0 skips the router lines (before ati-platform has the router). After the farmer install, CHECK_FARMER=1 also
# signs in as farmer_registry_user (Secret farmer/farmer-registry, pod in namespace farmer) through
# registry-db.db-proxy 5432 (expect registry-db-pri), 5433 (registry-db-rep) and the router (registry-db-pri).
set -eu
: "${CP:?set CP to a command that runs a shell command on a control-plane node}"
KUBECTL=${KUBECTL:-sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml}
cd "$(dirname "$0")/.."
# The router's image (it includes psql), so nothing new is pulled.
image=$(awk '/^dbRouter:/{r=1} r && /^  image: /{print $2; exit}' charts/ati-platform/values.yaml)
[ -n "$image" ] || { echo "dbRouter.image not found in charts/ati-platform/values.yaml" >&2; exit 1; }
ROUTER_HOST=db-router.db-proxy.svc.cluster.local

pod() { # namespace, then lines "host port database user ENV secret key"
  ns=$1; shift
  env="" tests="" seen=" "
  for t in "$@"; do
    set -- $t
    case $seen in *" $5 "*) ;; *)
      env="$env
        - {name: $5, valueFrom: {secretKeyRef: {name: $6, key: $7}}}"
      seen="$seen$5 " ;;
    esac
    tests="$tests
          printf '%-44s ' '$1:$2'; PGPASSWORD=\"\$$5\" psql \"host=$1 port=$2 dbname=$3 user=$4 connect_timeout=10\" -XAtc \"select current_user || '@' || current_database() || ' on ' || current_setting('cluster_name') || ', PostgreSQL sees ' || host(inet_client_addr())\" 2>&1 | tail -1"
  done
  manifest="apiVersion: v1
kind: Pod
metadata: {name: db-check, namespace: $ns, labels: {app.kubernetes.io/name: db-check}}
spec:
  restartPolicy: Never
  securityContext: {runAsNonRoot: true, runAsUser: 70, runAsGroup: 70, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: check
      image: $image
      command: [/bin/sh, -c]
      args:
        - |$tests
      env:$env
      securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
      resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}"
  printf '%s\n' "$manifest" | $CP "$KUBECTL apply -f - >/dev/null
    $KUBECTL -n $ns wait pod/db-check --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s >/dev/null || true
    $KUBECTL -n $ns logs db-check | sed 's/^/   /'
    $KUBECTL -n $ns delete pod db-check --wait=false >/dev/null"
}

MD="master_data master_data_user MD_PW master-data-db-user master-data-db-user-password"
AWE="awe awe_user AWE_PW awe-db-user awe-db-user-password"
AUDIT="audit_manager audit_manager_user AUDIT_PW audit-manager audit-manager-db-user"
echo "== Commons' users (expect commons-db, PostgreSQL sees 127.0.0.1)"
set -- "commons-postgresql 5432 $MD" "commons-postgresql 5433 $MD"
[ "${ROUTER:-1}" = 0 ] || set -- "$@" "$ROUTER_HOST 5432 $MD" "$ROUTER_HOST 5432 $AWE" "$ROUTER_HOST 5432 $AUDIT"
pod commons "$@"
if [ "${CHECK_FARMER:-0}" = 1 ]; then
  FR="farmer_registry farmer_registry_user FARMER_PW farmer-registry farmer-registry-db-user"
  echo "== the farmer registry's user (expect registry-db-pri on 5432 and the router, registry-db-rep on 5433; 127.0.0.1)"
  pod farmer "registry-db.db-proxy.svc.cluster.local 5432 $FR" "registry-db.db-proxy.svc.cluster.local 5433 $FR" "$ROUTER_HOST 5432 $FR"
fi
