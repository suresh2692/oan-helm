# ATI registry databases: PostgreSQL primary + replica

**Done 2026-11-30 (09:35–09:55 UTC).** The same setup as openg2p-test's pg-primary-01 / pg-replica-01 (its
INSTALL-RUNBOOK steps 6, 7, C, J), scaled to the ATI VMs. **No registry databases, roles or records yet**: those come
with each registry's Helm install.

| | registry-db-pri | registry-db-rep |
|---|---|---|
| Address | **10.1.165.204** | **10.1.165.203** |
| Role (sizing sheet) | PostgreSQL primary, read + write: farmer, crop, live, da | hot-standby replica: reporting (Superset) and backups |
| Requested | 16 vCPU · 64 GB · 4,000 GB | 60 vCPU · 128 GB · 4,000 GB |
| Delivered | 16 vCPU · 62.8 GiB · **1,515 GB** (15 GB root + 5 × 300 GB) | 60 vCPU · 125.8 GiB · **1,515 GB** (same) |
| OS | Ubuntu 24.04.4, KVM, Intel Xeon (Granite Rapids), UTC, NTP synced | same |
| Hostname | **`registry-db-pri`** (was `oan-registry-db`, renamed 2026-11-30) | **`registry-db-rep`** (was `oan-registry-db`) |
| PostgreSQL | 16.15 (Ubuntu package), cluster `16/main`, `cluster_name` registry-db-pri | same build, `cluster_name` registry-db-rep |

## Access

The VMs are reached over ATI's private network as the ATI admin user (passwordless sudo; there is no `ubuntu`
user on .204/.203). The access route and credentials are kept outside git. Passwords are never typed into commands,
files, environment variables or logs.

## What was done

| # | Step | Both / which | Detail |
|---|---|---|---|
| 1 | Data volume | both | LVM `vg_pgdata` (vdb–vdf, 5 × 300 GB, **linear**) → `lv_pgdata` 1.5 TB, **XFS** label `pgdata`, mounted at `/var/lib/postgresql` (`noatime`, fstab by UUID; backup `/etc/fstab.bak-pgdata`). More disks later: `pvcreate` → `vgextend vg_pgdata` → `lvextend -l +100%FREE` → `xfs_growfs /var/lib/postgresql`, online |
| 2 | Packages | both | `postgresql-16` 16.15-0ubuntu0.24.04.1, `pgbouncer` 1.22.0-1build4 (primary only); **held** with `apt-mark hold` so unattended upgrades can't restart PostgreSQL. `postgresql@.service` drop-in `RequiresMountsFor=/var/lib/postgresql`: PostgreSQL never starts on the empty root-disk directory |
| 3 | Cluster | primary | `pg_createcluster --locale C.UTF-8 16 main` with **data checksums on** (`createcluster.conf`: `create_main_cluster = false`, `initdb_options = '--data-checksums'`) |
| 4 | Settings | both | `/etc/postgresql/16/main/conf.d/50-openg2p.conf` from `hosts/pg/50-openg2p-{primary,replica}.conf` |
| 5 | Kernel | both | `/etc/sysctl.d/60-openg2p-postgresql.conf`: huge pages (primary **8,650**, replica **17,270**, both in use), `overcommit_memory 2` / ratio 80, `swappiness 10` |
| 6 | Logins | both | `postgres` superuser password and role `replicator` (LOGIN REPLICATION), both SCRAM-SHA-256. Set from a verifier computed on the host (`hosts/pg/scram-verifier.py`), so the plaintext never reached PostgreSQL |
| 7 | Replication | both | slot `registry_db_rep`; `pg_hba`: `host replication replicator 10.1.165.203/32 scram-sha-256`; replica built with `pg_basebackup -R -S registry_db_rep -X stream -c fast`. **Streaming, async, lag ≈ 0** |
| 8 | Role check | both | `pg-role-check` on **:8008** (`/primary`, `/replica`, `/health`), the same service as openg2p-test step C, for HAProxy |
| 9 | PgBouncer | all | **Since 2026-12-02: [PGBOUNCER.md](PGBOUNCER.md)**, PgBouncer on every PostgreSQL VM (.204, .203, .206) from [hosts/pg/pgbouncer/](hosts/pg/pgbouncer/), the only way in from the cluster (the workers' 5432 lines in `pg_hba.conf` are commented out `#direct-closed#`, their ufw 5432 rules removed) |
| 10 | Firewall | both | ufw on, default deny. Primary: 22 from anywhere, **5432 from 10.1.165.203 only**. Replica: 22 only |

### Settings, against openg2p-test

| Setting | openg2p-test pg-primary-01 | registry-db-pri | registry-db-rep |
|---|---|---|---|
| max_connections | 300 | 300 | 300 (must be ≥ primary) |
| shared_buffers / effective_cache_size | 16 GB / 44 GB | 16 GB / 44 GB | 32 GB / 88 GB |
| work_mem / maintenance_work_mem | 16 MB / 1 GB | 16 MB / 1 GB | 32 MB / 2 GB |
| max_worker_processes / parallel workers / per gather / maintenance | 64 / 64 / 2 / 8 | 16 / 16 / 2 / 4 | 60 / 60 / 4 / 8 |
| jit, wal_compression, autovacuum_max_workers | off, lz4, 6 | same | same |
| min/max_wal_size, max_slot_wal_keep_size | 1 / 4 GB, 20 GB | same | same |
| random_page_cost, effective_io_concurrency | 1.1, 200 | same (**assumes SSD**) | same |
| pg_stat_statements, track_io_timing, log_lock_waits, log_min_duration_statement 500 ms, log_temp_files 0 | yes | same | same |

### Where this differs from openg2p-test, and why

| | openg2p-test | Here | Why |
|---|---|---|---|
| Where settings live | `ALTER SYSTEM` → `postgresql.auto.conf` | `conf.d/50-openg2p.conf` per host | `pg_basebackup` copies `postgresql.auto.conf`; the replica is 4× the primary's size and needs its own values |
| Data checksums | off | **on** | detects storage corruption; free to turn on only at `initdb` |
| Data disk | root EBS, ext4 | LVM over 5 disks, XFS | the VMs came with 5 separate 300 GB disks; LVM lets ATI's missing capacity be added online |
| Replication password | in the replica's `postgresql.auto.conf` | in `~postgres/.pgpass` (600); `primary_conninfo` only names the file | keeps passwords out of config files |
| Package updates | not held | held | a minor release must be a planned restart, and the replica upgraded first |

## Secrets (locations only; nothing printed anywhere)

| Secret | Kept at | Used by |
|---|---|---|
| `postgres` superuser password | registry-db-pri `/root/.openg2p/postgres-password` (root, 600) | the Kubernetes Secret `commons-postgresql` (key `postgres-password`) when Commons/registries are installed: pipe it from this file, never paste it |
| `replicator` password | registry-db-rep `/root/.openg2p/replicator-password` and `/var/lib/postgresql/.pgpass` (postgres, 600) | streaming replication; on PostgreSQL only as a SCRAM verifier |

## Checks run (2026-11-30)

| Check | Result |
|---|---|
| `pg_stat_replication` on the primary | registry-db-rep, 10.1.165.203, **streaming**, async, replay lag 0.05 s; slot active, `wal_status reserved` |
| WAL flow (no tables created): CHECKPOINT on primary, then replica replay LSN | caught up (0/3015448 ≥ 0/3015410) |
| Write on the replica | `cannot execute CREATE TABLE in a read-only transaction` |
| TCP login as `postgres` with the stored password | OK, SSL on (Ubuntu snakeoil certificate) |
| Role check | primary: `/primary` 200, `/replica` 503; replica: `/replica` 200, `/primary` 503 |
| PgBouncer | 1.22.0 answering on 10.1.165.204:6432 and 127.0.0.1:6432 |
| Firewall | 5432 reachable from the replica, blocked from oan-sandbox-01 |
| `findmnt --verify`, services enabled | no errors; postgresql, pg-role-check (both), pgbouncer (primary) enabled + active |
| Data checksums, pg_stat_statements, version | on, loaded, 16.15 on both |
| Log errors | only the expected ones: one quoting slip of mine (a failed `SELECT`), the walreceiver stopping during the replica's restart, the read-only test |

## Cluster side (oan-cluster), 2026-11-30

Workers: **10.1.165.117, .118, .121, .123, .124** (`oan-cluster-worker-t4rlh-*`, 222 GB disks) and control plane
**.114, .120, .122** (`oan-cluster-master-pj6xc-*`) since 2026-12-07, when Rancher replaced every machine (new VMs, new
addresses). Until then: workers .105, .108–.111 (`jtzsx-*`, 32 vCPU / 64 GB, 29 GB disks), control plane .107, .112, .113.

### Worker addresses (when Rancher replaces the workers)

The VMs outside Kubernetes (PostgreSQL .203–.206, Garage .199–.202) let the cluster in from one list:
[`hosts/pg/pgbouncer/clients`](hosts/pg/pgbouncer/clients). Rancher gives replacement workers new addresses (any change
to the machine pool, e.g. its disk size or cloud-init, replaces them all). On 2026-12-07 the list held the 5 worker
addresses, the new workers were shut out of every database and Garage, and everything stopped (Keycloak
`Failed to obtain JDBC connection`, the registries, Garage 503). Since then the list is **ATI's server subnet
`10.1.165.0/24`**, so replacements need nothing here. Every connection still needs its credentials (PostgreSQL
passwords through PgBouncer, Garage S3 keys); PostgreSQL's 5432 stays closed. ATI's other clusters on the subnet can
reach those ports. To tighten it to oan-cluster's own range once ATI gives one (a VLAN or a reserved DHCP range), or
after any change to the list, with a login to each VM:

1. change `clients` (and commit);
2. each PostgreSQL VM: `hosts/pg/pgbouncer/apply.sh install <cmd>` (PgBouncer allow list, reload only);
3. each PostgreSQL VM: `hosts/workers-firewall.sh pg check <cmd>`, then `apply` (ufw 6432 and 8008);
4. each Garage VM: `hosts/workers-firewall.sh garage check <cmd>`, then `apply` (ufw 3900 and 3903).

`check` lists what `apply` adds and removes: it adds rules for the listed entries, and removes worker rules (comment
with "worker", or the start of the port's comment, as the hand-made "PG role check for HAProxy") of entries no longer
listed; other rules are never touched. Pods in crash-loop back-off come back by themselves within 5 minutes. New
workers also need the NFS client for ReadWriteMany volumes (`nfs-common`: in the worker pool cloud-init in Rancher,
FARMER-APP.md).

| What | Where | Detail |
|---|---|---|
| DB access for the workers | both VMs | Since 2026-12-02 only PgBouncer **6432** and the role check 8008 (ufw, from each worker); 5432 closed to them ([PGBOUNCER.md](PGBOUNCER.md)). Until then: `pg_hba` `host all all <worker>/32 scram-sha-256` × 5 and ufw 5432 too. Nothing else on the subnet (masters, oan-sandbox-01) can reach them |
| VM addresses | release `ati-platform` (`values/ati-platform.yaml` → `vms`) → namespace `infra` | Services `registry-db-pri` (5432, 8008, 6432) and `registry-db-rep` (5432, 8008) with EndpointSlices to 10.1.165.204 / .203. **The VM IPs live only here** |
| HAProxy | release `ati-platform` (`charts/ati-platform/templates/proxy*.yaml`) → namespace `db-proxy` | DaemonSet `haproxy` (haproxy:3.2.25), one pod per worker; ConfigMap `haproxy-config` |
| **What apps use** | `registry-db.db-proxy.svc.cluster.local` | **5432** read-write (primary) · **5433** read-only (replica). `registry-db-read` = read-only on 5432 and 5433. From ati-platform 0.6.0 HAProxy sends both to PgBouncer :6432 on the VM ([PGBOUNCER.md](PGBOUNCER.md)); the old `:6432` entry is gone |

First applied with `kubectl` (2026-11-30), then adopted by the Helm release `ati-platform` (`install/ati-platform.sh`). `kubectl` / `helm` run on a control-plane node (e.g. 10.1.165.114): `sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml …`, `sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml …` (helm v3.22.1). Visible in Rancher under Service
Discovery and Workloads, namespaces `infra` and `db-proxy` (not in a Rancher project yet).

Verified: on all 5 HAProxy pods the role checks put `registry-db-pri` UP for read-write and PgBouncer and
`registry-db-rep` UP for read-only (the opposite entries DOWN, as designed). A `pg_isready` pod on each worker:
5432, 5433 and 6432 all accepting. That also proves Calico SNATs pod traffic to the worker IP, which the VM firewalls allow.

## commons-db (10.1.165.206), 2026-11-30

Commons' own PostgreSQL, a **separate server** from the registry DBs (user's decision). **Single read-write server**,
no replica (one can be added later with `pg_basebackup`, as for registry-db-rep).

| | |
|---|---|
| VM | `oan-common-db-01` (cloud-init's own name, so kept), Ubuntu 24.04.4, 8 vCPU / 31.3 GiB, 15 GB root + 1 × 300 GB |
| Disk | `hosts/pg/disks.sh /dev/vdb`: LVM `vg_pgdata/lv_pgdata` 299.8 GB XFS at `/var/lib/postgresql` |
| PostgreSQL | 16.15, held; cluster `16/main`, `cluster_name` **commons-db**, C.UTF-8, **data checksums on**; settings `hosts/pg/50-openg2p-commons.conf` (300 connections, 8 GB shared_buffers, 22 GB cache, 8 workers, jit off, lz4 WAL, pg_stat_statements) |
| Kernel | `hosts/pg/60-openg2p-postgresql-commons.conf`: 4,335 huge pages (4,106 used), overcommit 2/80, swappiness 10 |
| `postgres` password | generated on the VM, `/root/.openg2p/postgres-password` (root, 600); PostgreSQL got only the SCRAM verifier. For the k8s Secret `commons/commons-postgresql` |
| Access | `pg_hba` + ufw: 5432 and 8008 from the 5 workers only; SSH |
| Role check | `pg-role-check` :8008 (`/primary` 200, `/replica` 503) |
| In the cluster | `ati-platform` 0.2.0 (revision 2): Service `infra/commons-db` → .206; HAProxy `commons_rw` :15432 / `commons_ro` :15433 (both to commons-db until a replica exists); Service **`db-proxy/commons-db`** 5432 RW / 5433 RO; names **`commons/commons-postgresql`** (5432/5433) and **`commons/commons-postgresql-read`** (5433) |
| Verified | HAProxy `commons_primary/commons-db` UP on all 5 pods; `pg_isready` OK through `commons-postgresql:5432/5433`, `commons-postgresql-read:5433` and `registry-db.db-proxy:5432` from pods on two workers |

**Consequence of the separate server (for the registry installs):** each registry's db-seed job reaches its own DB,
`master_data` and `awe` through one host (`global.postgresqlHost`). The registries therefore need a database-name router
(PgBouncer) in front of both servers, or a post-renderer patch on every registry install. Plan: the router (keeps
Rancher installs working). Registry values must also set `global.postgresqlHost` to it instead of the chart default
`commons-postgresql` (which is now Commons' server).

## service-db (10.1.165.205): installed 2026-12-03

A **single read-write server**: PostgreSQL and PgBouncer on the same VM, no replica (one can be added later with
`pg_basebackup`, as for registry-db-rep). Set up from this repository by **`hosts/pg/apply.sh`**: the steps done by hand
on .204 / .203 / .206 above, as one idempotent script, so a rebuild or a settings change is the same command.

| | |
|---|---|
| VM | `oan-service-db-01` (cloud-init's own name, kept), Ubuntu 24.04.4, **16 vCPU / 62 GiB** (= registry-db-pri), 15 GB root + **2 × 300 GB** (vdb, vdc: blank) |
| Disk | vdb + vdc -> LVM `vg_pgdata/lv_pgdata` (~600 GB) XFS at `/var/lib/postgresql` (`disks.sh`, run by the script) |
| PostgreSQL | **16.15** (`postgresql-16` 16.15-0ubuntu0.24.04.1, the same build as the other three), held; cluster `16/main`, `cluster_name` **service-db**, C.UTF-8, data checksums on; settings [50-openg2p-service-db.conf](hosts/pg/50-openg2p-service-db.conf) = registry-db-pri's (same VM size: 300 connections, 16 GB shared_buffers, 44 GB cache, 16 workers, jit off, lz4 WAL, pg_stat_statements) |
| Kernel | [60-openg2p-postgresql-service-db.conf](hosts/pg/60-openg2p-postgresql-service-db.conf): 8,650 huge pages, overcommit 2/80, swappiness 10 |
| `postgres` password | generated on the VM, `/root/.openg2p/postgres-password` (root, 600); PostgreSQL gets only the SCRAM verifier |
| PgBouncer | 1.22.0 from [hosts/pg/pgbouncer/](hosts/pg/pgbouncer/), the same files as on the other three ([PGBOUNCER.md](PGBOUNCER.md)) |
| Access | ufw: SSH; PgBouncer **6432** and the role check **8008** from the 5 workers only. **5432 is never opened** to the network (no worker lines in `pg_hba.conf`): the state the other VMs reached with `close-direct` |
| Used by | namespaces **a2c** (A2C), **grievance**, **farmer-app**, **da-app** (DA services). Each app gets its own database and user on this server |
| In the cluster | **installed 2026-12-03** with ati-platform **0.7.0** (revision 7): Service **`db-proxy/service-db`** (**5432 read-write, 5433 read-only**: the same server, no replica) -> HAProxy on the caller's node -> PgBouncer :6432 on .205; Service `infra/service-db` -> 10.1.165.205 (from `vms`). Apps in any namespace set their database host to **`service-db.db-proxy.svc.cluster.local`**; a new namespace needs no change here. Values: `vms` + `proxy.servers` in `values/ati-platform.yaml` |

### Install (done 2026-12-03, 08:50-08:53 UTC; the same commands for a rebuild or a settings change)

```sh
cd environments/ati
hosts/pg/apply.sh service-db check   <reach .205>   # read-only: what is there, what install would do
hosts/pg/apply.sh service-db install <reach .205>   # volume, PostgreSQL, settings, password, role check, ufw
hosts/pg/pgbouncer/apply.sh install  <reach .205>   # PgBouncer :6432 (role check /primary then 200)
hosts/pg/pgbouncer/apply.sh status   <reach .205>
```

| Step | Result |
|---|---|
| `check` (before) | both disks blank, nothing installed, `postgresql-16` 16.15-0ubuntu0.24.04.1 available, every tool the script uses present |
| `apply.sh service-db install` | volume `vg_pgdata/lv_pgdata` **599.7 GB** XFS at `/var/lib/postgresql`; `postgresql-16` / `-client-16` 16.15-0ubuntu0.24.04.1 + `postgresql-common` 257build1.1, held; cluster `16/main` C.UTF-8, data checksums on, `cluster_name` service-db; huge pages 8,650 reserved, 8,393 needed and in use; overcommit 2, swappiness 10; `postgres` password set (SCRAM verifier only), TCP sign-in OK with TLS; role check enabled; ufw on: 22, 8008 from the 5 workers; 0 errors in the log |
| `pgbouncer/apply.sh install` | PgBouncer 1.22.0-1build4, held; sign-in through 6432 (TLS, SCRAM) as `postgres`, PostgreSQL sees 127.0.0.1; role check `/primary` **200** (`pooler: up`), `/replica` 503; ufw 6432 from the 5 workers, 5432 from none; no worker line in `pg_hba.conf` |
| Reachability (TCP) | from a pod on a worker: 6432 open, 8008 open, **5432 closed**; from a control-plane node (.113) and oan-sandbox-01 (.208): 6432, 8008, 5432 all closed (SSH only) |

### Cluster side: ati-platform 0.7.0 (installed 2026-12-03, revision 7)

The chart's new list `proxy.servers`: one entry per further PostgreSQL server, each with its own HAProxy ports and
Service `db-proxy/<name>`. The registry and Commons paths are untouched: 0.7.0 with an empty list renders exactly like
0.6.1. The chart refuses a name of an existing Service, a bad name, an HAProxy port used twice (or a fixed one), a VM
not in `vms`, or a VM port it doesn't list.

| Check | Result |
|---|---|
| `helm template` 0.6.1 vs 0.7.0, no servers | identical (apart from the router password `helm template` makes up offline, never applied) |
| with `service-db` | adds the HAProxy block (25432/25433 -> `service-db.infra:6432`, role check `/primary`), 2 container ports, Service `db-proxy/service-db`, Service + EndpointSlice `infra/service-db` -> 10.1.165.205 |
| `haproxy -c` (haproxy 3.2.25, the rendered file) | valid |
| 7 wrong values | each refused with its message |
| `DIFF=1 install/ati-platform.sh` against the cluster | 3 new objects (the Services and EndpointSlice above), 2 changed (ConfigMap `haproxy-config`, DaemonSet `haproxy`); the rest only old `last-applied` annotations and the offline router password, as at every upgrade |

Effect of the upgrade: the HAProxy pods restart one worker at a time (config checksum), so open database connections
through each worker's HAProxy are closed once and the apps reconnect (as at the 0.6.1 upgrade).

Installed 2026-12-03 11:07 UTC from Rancher (Upgrade, Edit YAML: the `vms` entry and `proxy.servers` added; RANCHER.md,
"Edit YAML"). The next scripted run (`install/ati-platform.sh`) gives the same result from the files.

| Check after the install | Result |
|---|---|
| release objects (`helm get manifest` + `get hooks`) vs `helm template` of the git files | 56 = 56, identical (apart from the router password an offline render makes up) |
| DaemonSet `db-proxy/haproxy` | 5/5 updated and ready |
| HAProxy stats on each of the 5 pods | `srv_service_db_primary/service-db` **UP** |
| `service-db.db-proxy` 5432 and 5433 (TCP + PostgreSQL SSLRequest, from .113) | answered by PgBouncer on .205 |
| Service `infra/service-db` | EndpointSlice -> 10.1.165.205 |

### The script

| File | What |
|---|---|
| [hosts/pg/servers](hosts/pg/servers) | one line per server the script manages: name, address, data disks. Only `service-db`: the three VMs set up by hand are not listed, so it never runs there |
| [hosts/pg/apply.sh](hosts/pg/apply.sh) | `apply.sh <server> check\|install <command that reaches the VM>`: sends the files below, runs `install.sh` there as root, removes them |
| [hosts/pg/install.sh](hosts/pg/install.sh) | on the VM: data volume -> packages (pinned 16.15, held) -> cluster (checksums) -> settings + kernel -> start -> password -> role check -> ufw; then a summary |

Safety built in: it stops on any VM that doesn't have the server's address (`servers`), and before creating the
volume unless every listed disk is blank. A new settings file is first read by PostgreSQL itself (`postgres -C`): if
invalid, the previous file is put back and nothing changes (an invalid file would otherwise stop PostgreSQL at its next
restart). Huge pages are checked against what PostgreSQL needs before its first start (stops if too few). A changed
setting is reloaded; one that needs a restart waits for `RESTART=1`. The password is generated once and never
replaced or printed.

**Tested 2026-12-03** (Docker, Ubuntu 24.04 with systemd, arm64; the real scripts, run as a sudo user the way they run
over SSH; test sizes 128 MB): fresh `check`; `install` with too few huge pages (stopped before PostgreSQL started,
kernel untouched); full `install` (16.15 held, checksums on, huge pages in use, SCRAM sign-in over TCP, ufw 22 + 8008 x 5,
no 5432 rule, no worker `pg_hba` line); a second `install` (no change, no restart); a reload setting (applied, no
restart); a restart setting (waits, then `RESTART=1` restarts); an invalid value (refused, previous file back,
PostgreSQL untouched); a wrong VM (refused); no data volume + missing disks (refused before any package);
`pgbouncer/apply.sh install` on top (sign-in through 6432, role check `/primary` 200 with `pooler: up`, ufw 6432 x 5);
a container restart (PostgreSQL, PgBouncer, role check, ufw all back). Found and fixed while testing: PostgreSQL
reports a restart-only change as "could not be applied", which the first version took for an error; an invalid
value was only noticed after it had been installed.

## Still to do

| # | Item | Needs |
|---|---|---|
| 1 | **Disk: 2.5 TB short on each** (1,515 of 4,000 GB) | ATI. Ideally one more large disk per VM; it joins the volume online (step 1) |
| 2 | **Confirm SSD/NVMe** backing (virtio reports every disk as rotational) | ATI. If it's HDD, set `random_page_cost` back to 4 and `effective_io_concurrency` to 2 |
| 3 | ~~Hostnames~~ **done 2026-11-30** with `hosts/set-hostname.sh` (cloud-init `preserve_hostname: true`); replication unaffected | — |
| 4 | ~~App access for the Kubernetes workers~~ **done 2026-11-30**, see *Cluster side* below | — |
| 5 | Replica access for Superset / backups (`pg_hba` + ufw on .203) | who connects, from where |
| 6 | Per registry, after its install: `ALTER ROLE <app user> SET max_parallel_workers_per_gather = 0, idle_in_transaction_session_timeout = '60s', plan_cache_mode = force_custom_plan`; per-table autovacuum; transaction pooling for its database if its apps allow it (one line, [PGBOUNCER.md](PGBOUNCER.md)) | the registries |
| 7 | Backups (pgBackRest or similar, from the replica) and monitoring (postgres-exporter, Alloy) | storage target; the cluster |
| 8 | A reboot test of both VMs (fstab, huge pages, service order) | a window with ATI's console available, in case a VM doesn't come back |

## Files

| File | Goes to |
|---|---|
| `hosts/pg/50-openg2p-primary.conf`, `50-openg2p-replica.conf` | `/etc/postgresql/16/main/conf.d/50-openg2p.conf` |
| `hosts/pg/60-openg2p-postgresql-primary.conf`, `-replica.conf` | `/etc/sysctl.d/60-openg2p-postgresql.conf` |
| `hosts/pg/pg-role-check.py`, `.service` | `/usr/local/bin/pg-role-check`, `/etc/systemd/system/pg-role-check.service` (all three VMs; updated by `hosts/pg/pgbouncer/apply.sh`) |
| `hosts/pg/pgbouncer/` | `/etc/pgbouncer/` and a systemd drop-in on all three VMs, by its `apply.sh` ([PGBOUNCER.md](PGBOUNCER.md)) |
| `hosts/pg/scram-verifier.py` | `/usr/local/sbin/pg-scram-verifier` (both, root 700) |
| `hosts/pg/servers`, `apply.sh`, `install.sh` | sets up a server listed in `servers` (service-db) from the files here; see "service-db" |
| `hosts/pg/50-openg2p-service-db.conf`, `60-openg2p-postgresql-service-db.conf` | on service-db, the same places as above (by `install.sh`) |
