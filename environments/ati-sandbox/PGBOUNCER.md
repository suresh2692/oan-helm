# Database path: HAProxy + PgBouncer (installed 2026-12-02)

Every PostgreSQL connection from oan-cluster goes through HAProxy and through PgBouncer on the database VM:

```
app pod
  -> Service db-proxy/registry-db (5432 read-write, 5433 read-only)      registries
     or db-proxy/commons-db (5432 / 5433; commons/commons-postgresql points here)   Commons
  -> the HAProxy pod on the app's own worker (DaemonSet db-proxy/haproxy)
  -> the VM its role check picks (:8008 /primary or /replica)
  -> PgBouncer :6432 on that VM            (pools connections)
  -> PostgreSQL 127.0.0.1:5432 on the same VM
```

The registries' one-host jobs (db-seed, sanity, reporting views, id-generator) start one step earlier, at the
database router `db-proxy/db-router` (FARMER.md, "Database"), which only picks the server by database name and then
takes the same path. After `close-direct` (below) PostgreSQL accepts nothing from the workers on 5432: there is no
other way in.

## HAProxy: where and how (in the cluster)

| | |
|---|---|
| Installed by | Helm release **`ati-platform`** (namespace `infra`), chart [charts/ati-platform](charts/ati-platform/), with [install/ati-platform.sh](install/ati-platform.sh) (plain, pinned Helm; or Rancher, RANCHER.md). No Docker anywhere: the image runs as a pod under RKE2's containerd |
| Runs as | DaemonSet **`db-proxy/haproxy`**, image `haproxy:3.2.25`, one pod per worker (5), non-root, read-only root filesystem ([templates/proxy.yaml](charts/ati-platform/templates/proxy.yaml)) |
| Configured by | ConfigMap **`db-proxy/haproxy-config`** (`haproxy.cfg`), rendered by [templates/proxy-config.yaml](charts/ati-platform/templates/proxy-config.yaml) from the values `proxy` and `vms` in [values/ati-platform.yaml](values/ati-platform.yaml). Never edited in the cluster: a change is a values edit + `install/ati-platform.sh`; the pods then restart one worker at a time (config checksum) |
| Reaches the VMs through | Services + EndpointSlices in namespace `infra`, one per VM (`registry-db-pri` -> 10.1.165.204, `registry-db-rep` -> .203, `commons-db` -> .206, `garage-1..4`), from `vms`: the only place the VM addresses live |
| Apps reach it through | Services in `db-proxy` with `trafficDistribution: PreferSameNode` (each app uses the HAProxy on its own worker): `registry-db` 5432/5433, `registry-db-read` (read-only on both), `commons-db` 5432/5433, `garage` 3900/9000; stats + metrics `haproxy-metrics:8404` (`/stats`, `/metrics`) |
| Picks the VM by | the role check on each VM (`pg-role-check`, :8008): `/primary` 200 on the server that accepts writes, `/replica` 200 on a streaming replica less than 30 s behind. Both now also answer 503 while the VM's PgBouncer is down, so HAProxy skips that VM (the read-only port then falls back to the primary). A promotion is followed by itself |

| HAProxy port (container) | Service:port | Sends to |
|---|---|---|
| 5432 `pg_rw` | `registry-db:5432` | the registry VM answering `/primary` (.204), port `proxy.postgres.port` |
| 5433 `pg_ro` | `registry-db:5433`, `registry-db-read:5432/5433` | the VM answering `/replica` (.203); the primary while no replica is healthy |
| 15432 `commons_rw` / 15433 `commons_ro` | `commons-db:5432` / `:5433` | commons-db (.206), port `proxy.commonsDb.port` |
| 25432 `srv_service_db_rw` / 25433 `srv_service_db_ro` (0.7.0, installed 2026-12-03) | `service-db:5432` / `:5433` | service-db (.205), PgBouncer 6432; one entry of `proxy.servers` (any further server: its own entry and ports) |
| 3900, 9000 `garage_s3` | `garage:3900`, `:9000` | the 4 Garage VMs, health-checked |

`proxy.postgres.port` and `proxy.commonsDb.port` are **6432** (PgBouncer). ati-platform **0.6.0** made them values
(0.6.1: the router setup Job fix, below);
before, HAProxy went to PostgreSQL's 5432 and had a separate `:6432` entry for PgBouncer on .204 only, which nothing
used (removed). The chart refuses to render if a VM doesn't list the port in `vms[].ports` (its `infra` Service
forwards only the listed ports).

## PgBouncer (on every PostgreSQL VM)

PgBouncer 1.22.0 (Ubuntu 24.04's package, pinned and held) on **registry-db-pri (.204), registry-db-rep (.203),
commons-db (.206) and service-db (.205, since 2026-12-03, DB-SETUP.md)**, all with the **same files** from [hosts/pg/pgbouncer/](hosts/pg/pgbouncer/). Like PostgreSQL and
Garage, a VM program installed from this repository by a script (VMs are not Kubernetes, so not Helm); the script is
idempotent and every setting is in the files.

| File | What |
|---|---|
| [pgbouncer.ini](hosts/pg/pgbouncer/pgbouncer.ini) | every setting (below) |
| [pgbouncer_hba.conf](hosts/pg/pgbouncer/pgbouncer_hba.conf) | who may connect: the Kubernetes workers (lines added from `clients`) and the VM itself; the admin console only over the local socket |
| [clients](hosts/pg/pgbouncer/clients) | what may connect from oan-cluster (the subnet 10.1.165.0/24 since 2026-12-07: worker addresses change), the one list for every VM outside Kubernetes: pgbouncer_hba lines, ufw 6432 rules, what `close-direct` closes on 5432; ufw 8008 and Garage through `hosts/workers-firewall.sh` |
| [pgbouncer.service.conf](hosts/pg/pgbouncer/pgbouncer.service.conf) | systemd drop-in: start after PostgreSQL, restart on failure, 8192 file descriptors |
| [install.sh](hosts/pg/pgbouncer/install.sh) | runs on the VM as root: `install`, `status`, `close-direct`, `open-direct` |
| [apply.sh](hosts/pg/pgbouncer/apply.sh) | sends the files to one VM and runs `install.sh` there |
| [../pg-role-check.py](hosts/pg/pg-role-check.py), [.service](hosts/pg/pg-role-check.service) | the role check, now also checking PgBouncer (`POOLER_PORT=6432`); installed by the same script |

**Sign-in.** Each app signs in with its **own** PostgreSQL user and password, exactly as before. PgBouncer reads that
user's stored SCRAM secret from PostgreSQL (`auth_query` -> function `pgbouncer.local_lookup`) and passes the sign-in
through. No password is stored on the VM: the lookups sign in as role **`pgbouncer_local`**, which has no password and
can sign in only over the local socket as the OS user `postgres`, i.e. PgBouncer itself (a `pg_hba.conf` peer line +
a `pg_ident.conf` map that `install.sh` adds). So a new database, a new user, or **any** password change (the
superuser's included) needs nothing here. `postgres` can still sign in through PgBouncer: the charts' database-creation
jobs and the router's setup Job need that.

**Pooling.** One pool per database + user.

| Mode | For | What it gives |
|---|---|---|
| **session** (default: every database not listed) | Commons (Keycloak, ODK, MOSIP/Java services, ...), the registries' other databases | a client keeps one PostgreSQL connection for its session, so everything works as on a direct connection; PostgreSQL connections are reused between client sessions; at most `default_pool_size` (100) per database + user, clients above that wait (up to `query_wait_timeout`, 120 s) |
| **transaction** (listed per database) | `farmer_registry` (staff/partner APIs, Celery; load-tested this way on openg2p-test, steps J-M) | clients share PostgreSQL connections between transactions: 80 clients ran on 40 connections in the test. `pool_size=40`, `max_db_connections=60` |

A database moves to transaction pooling with one line in `[databases]`, once its apps are known not to keep session
state across transactions (`SET`, advisory locks, `LISTEN`, SQL-level `PREPARE`, temporary tables; protocol-level
prepared statements, as asyncpg and JDBC use them, are fine). A database whose apps need more than 100 connections per
user gets its own `pool_size` the same way.

**Other settings:** TLS to clients that ask for it (PostgreSQL's own certificate on the VM, as PostgreSQL offered TLS
before); none between PgBouncer and PostgreSQL (loopback). `max_client_conn` 2000 per VM. Connect-time settings other
than PgBouncer's defaults are **refused**, not dropped: e.g. a `search_path` sent at connect time would be accepted but
silently not applied (PostgreSQL 16). Exception: `search_path` is **ignored** (the database/role default applies),
because Keycloak's JDBC driver sends `search_path=public` (= the default) and was refused at first (see "Installed").
An app that needs another search_path gets it as a role setting (`ALTER ROLE <user> SET search_path = ...`), which works
through PgBouncer. The router (registry jobs only) still refuses unknown parameters, including `options`. Admin console, on the VM: `sudo -u postgres psql -h /var/run/postgresql -p 6432 -U pgbouncer_admin
pgbouncer` (`SHOW POOLS;`, `SHOW CLIENTS;`). Log: `/var/log/postgresql/pgbouncer.log`.

**To change anything:** edit the file here, then `apply.sh install <reach the VM>` for each PostgreSQL VM. The script
first starts the new configuration on a spare local port and stops if it doesn't start cleanly (nothing changed);
then it reloads PgBouncer (no connection dropped), or restarts it when a setting changed that PgBouncer only reads at
start (it asks PgBouncer which: `SHOW CONFIG`). New workers (Rancher replaced them): DB-SETUP.md, "Worker addresses".

## Install (done 2026-12-02, see "Installed"; the same steps for a rebuild)

```sh
cd environments/ati
for vm in <registry-db-pri> <registry-db-rep> <commons-db>; do                 # primary before its replica
  hosts/pg/pgbouncer/apply.sh status  <reach $vm>    # read-only: what runs now, connections per database/user
done
hosts/pg/pgbouncer/apply.sh install <reach registry-db-pri>   # PgBouncer listens on 6432; nothing uses it yet
hosts/pg/pgbouncer/apply.sh install <reach registry-db-rep>
hosts/pg/pgbouncer/apply.sh install <reach commons-db>
install/db-admin-secret.sh registry-db-admin <reach registry-db-pri>   # the router's setup Job (FARMER.md)
install/db-admin-secret.sh commons-db-admin  <reach commons-db>
DIFF=1 install/ati-platform.sh     # 0.3.0 -> 0.6.1: HAProxy to 6432, the router, the descriptions
install/ati-platform.sh            # HAProxy pods restart one worker at a time; apps reconnect
install/db-check.sh                # every line: the expected server, "PostgreSQL sees 127.0.0.1"
hosts/pg/pgbouncer/apply.sh status <reach each VM>   # "straight from the network" column: 0 everywhere
hosts/pg/pgbouncer/apply.sh close-direct <reach each VM>   # only after the two checks above
```

On each VM `install` changes: the `pgbouncer` package (installed on .203/.206; on .204 already there), its files in
`/etc/pgbouncer`, a systemd drop-in, one line at the top of `pg_hba.conf` and one in `pg_ident.conf` (PostgreSQL
**reloads**, no restart), role `pgbouncer_local` + function `pgbouncer.local_lookup` (made on the primaries; the replica
gets them by replication), the role check (restarted; HAProxy doesn't notice), ufw 6432 from the workers. On .204 the
old PgBouncer configuration (no databases, unused) is replaced, with a restart.

While HAProxy's pods restart (ati-platform upgrade), each worker's open database connections are closed once and the
apps reconnect: a short blip per worker. Commons is not in use yet (no DNS), so now is a good time.

`close-direct` comments out the workers' lines in `pg_hba.conf` (marked `#direct-closed#`, backup kept) and removes
their ufw 5432 rules. Replication (.203 -> .204), the role check and PgBouncer itself use other lines and are untouched.

## Installed (2026-12-02, 09:47-09:58 UTC)

| Step | Result |
|---|---|
| `status` on .204 / .203 / .206 (before) | as expected; Commons had at most 8 connections per app, all direct |
| `install` on .204, .203, .206 | PgBouncer up on 6432 everywhere, `pooler: up` in the role checks, `postgres` signs in through it (TLS, SCRAM); PostgreSQL only reloaded; replication streaming throughout |
| `db-admin-secret.sh` registry-db-admin, commons-db-admin | both Secrets in `db-proxy` |
| `ati-platform.sh` 0.6.0 | applied (HAProxy pods restarted one worker at a time, router up), but the router's setup Job failed: Kubernetes turns `$$` in a container's args into `$`, so `DO $$ ... $$` reached PostgreSQL as `DO $ ...` (the Docker test ran the script without that step). Fixed in **0.6.1** (`$do$`; the chart's other containers checked: nothing else changes) |
| `ati-platform.sh` 0.6.1 | **deployed, revision 5**; setup Job Complete on both servers |
| HAProxy, all 5 pods | registry-db-pri UP for writes, registry-db-rep UP for reads, commons-db UP, garage-1..4 UP |
| `db-check.sh` + a check as `postgres` | commons-postgresql 5432/5433, the router (master_data, awe, audit_manager), registry-db 5432 (-> registry-db-pri) and 5433 (-> registry-db-rep): all through PgBouncer (PostgreSQL sees 127.0.0.1) |
| `close-direct` on all three | done; a pod connecting straight to any server's 5432 times out; through HAProxy works; replication streaming, lag 0 |
| **Keycloak** | its JDBC driver sends `search_path=public` at connect time; PgBouncer refused it, so Keycloak could not open new connections from the switch (09:52) until `search_path` was added to `ignore_startup_parameters` (09:55, reload, all three VMs). Since then: connected through PgBouncer, no errors; no other Commons pod logged a database error |

Three idle connections (awe x2, audit_manager) opened at 06:01 straight to commons-db's 5432 were still listed after
the switch: their HAProxy pods were replaced, which never tells PostgreSQL. They are dead (the apps reconnected through
PgBouncer) and go when TCP keepalive notices (about 2 h).

## Tested (2026-12-02, Docker, Ubuntu 24.04 VMs with systemd)

Three VMs as here (primary + streaming replica + commons, pg_stat_statements, worker `pg_hba` lines, ufw, the role
check, the old PgBouncer on the primary as on .204), HAProxy with the config the chart renders, the router and its
setup Job as rendered; the real `apply.sh` / `install.sh`.

| Test | Result |
|---|---|
| `install` on commons, on the primary (old PgBouncer config: restart), on the replica; again with nothing changed | all OK; the repeat only reloads. Then once more from scratch with the final files, in the order of "Install" |
| `install` on the replica before its primary | refused: "run install on the primary first" |
| 5432 / 5433 / commons 5432 / 5433 through HAProxy | primary / replica / commons-db, PostgreSQL sees 127.0.0.1 |
| TLS required by the client; TLS off | both work |
| `postgres` through HAProxy (database-creation jobs) | works; also right after its password was set again |
| wrong password; old password after a change; the lookup alias; the admin console over TCP; `pgbouncer_local` over TCP | all refused |
| asyncpg, 80 clients x 30 transactions with prepared statements, on `farmer_registry` (transaction, pool 40) | 2400/2400, on 40 PostgreSQL connections |
| asyncpg pool, SQLAlchemy + asyncpg, psycopg2 | all OK |
| session pool (`master_data`): `SET`, advisory lock, temporary table, LISTEN/NOTIFY | all kept |
| `search_path` / `options` sent at connect time | refused with a clear error (it was silently ignored while tracked) |
| router setup Job (as `postgres`, through HAProxy -> PgBouncer) and sign-ins through the router | OK; farmer -> primary, Commons users -> commons-db; superuser, other database, wrong server refused |
| router password in either server's log, PgBouncer's log, `pg_stat_statements` | 0 |
| PgBouncer stopped on the replica | role check 503 `pooler: down`; HAProxy sends 5433 to the primary; back when it starts |
| PgBouncer killed on the primary | systemd restarts it within 2 s |
| `close-direct` / `open-direct` | direct 5432 refused / allowed again; through HAProxy works throughout |
| a setting PgBouncer reads only at start changed | detected (`SHOW CONFIG`), restart instead of reload |
| `install/db-check.sh` pods (with the test addresses) | every line: the expected server, 127.0.0.1 |

Found and fixed while testing: the trial-run folder unreadable by PgBouncer; `postgres` as PgBouncer's lookup user
cannot sign in as a client (hence `pgbouncer_local`); a `[users]` entry does the same to that user (no `[users]`
section); `search_path` silently dropped; reload not forgetting users; 80 sign-ins at once opened 16 lookup
connections that then sat idle (lookup pool now 5: same result, 5 connections); HAProxy's warning that a frontend and
backend share the name `garage_s3` (HAProxy 3.3 refuses it; the backend is now `garage_nodes`). Not caught by Docker,
found on the cluster: Kubernetes' `$$` -> `$` in container args; Keycloak's `search_path` (above).

## Undo

- Back to PostgreSQL directly: `apply.sh open-direct` on each VM, then `proxy.postgres.port` and
  `proxy.commonsDb.port` to 5432 in `values/ati-platform.yaml` and `install/ati-platform.sh`. PgBouncer can keep running.
- PgBouncer off on a VM (after the above): `sudo systemctl disable --now pgbouncer`.
- One database back to session pooling: delete its line in `[databases]`, `apply.sh install` on each VM.

## Upgrading PgBouncer

Planned, like PostgreSQL's minor releases: change `PGB_VERSION` in `install.sh` (and the files if the new version
needs it), test, then `apply.sh install` on the replica first, then the primary, then commons-db (each restarts
PgBouncer: its clients reconnect).
