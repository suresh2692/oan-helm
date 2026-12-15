# Farmer registry on oan-cluster (installed 2026-12-03; every install hook done 2026-12-05, revision 4)

Release `farmer-registry`, namespace `farmer`. Both names are fixed: the database and user names come from the release
name (`farmer_registry`, `farmer_registry_user`, `farmer_registry_idgenerator`).

| File | What |
|---|---|
| [farmer-registry.chart](farmer-registry.chart) | `openg2p-farmer-registry` **1.0.2-staging.5** + sha256 (= oan-helm `repository/staging/SHA256SUMS` and `releases/channels.json`) |
| [values/farmer.yaml](values/farmer.yaml) | ATI's settings, after [values/domain.yaml](values/domain.yaml) |
| [install/farmer.sh](install/farmer.sh) | checks the pin and the prerequisites, then `helm upgrade --install` (`DRY=1`: server dry run) |
| [install/farmer-secrets.sh](install/farmer-secrets.sh) | the Secrets the chart reads but does not create |
| [install/db-admin-secret.sh](install/db-admin-secret.sh), [install/db-check.sh](install/db-check.sh) | each database server's admin password as a Secret in `db-proxy` (for the router's setup Job); an end-to-end check of the database paths (HAProxy, PgBouncer, the router) |
| `ati-platform` **0.6.1** | adds the database router `db-proxy/db-router`, configured entirely from `dbRouter` in [values/ati-platform.yaml](values/ati-platform.yaml), and sends HAProxy's PostgreSQL traffic to PgBouncer on the VMs ([PGBOUNCER.md](PGBOUNCER.md)) |

## Install result (2026-12-03)

`install/farmer.sh`, twice; Helm status **failed** both times, at the first install hook, as expected without ATI's DNS.

| Item | Result |
|---|---|
| Revision 1 (11:39 UTC) | failed: post-install hook `registry-iam-register-1` (gets a token from `https://keycloak.oan.ati.gov.et`; from a farmer pod that name gives "Name does not resolve", every in-cluster name resolves) |
| Done before the hook | database `farmer_registry` on registry-db-pri (86 tables; `farmer_registry_user` signs in through `registry-db.db-proxy`) and `farmer_registry_idgenerator`; farmer's Keycloak client in the staff realm (keycloak-init, in-cluster address; Secret `farmer-registry-staff-portal`); Secrets `farmer-registry`, `-idgenerator`, `-awe-callback-hmac` |
| Celery beat | **OOMKilled** at start: the chart's `CELERY_OPTS` set no `--concurrency`, so Celery started one process per CPU (32 on ATI's workers) under a 1536Mi limit; the worker idled with 33 processes (it ran out of memory under load on openg2p-test). Fixed in `values/farmer.yaml`: `--concurrency=4` for both, the worker with the options proven on openg2p-test |
| Revision 2 (11:58 UTC) | applies the Celery fix; failed at the same hook (`registry-iam-register-2`). Celery beat 0 restarts, 467 MiB; worker 355 MiB |
| Running | staff API, staff UI, partner API, Celery worker + beat, id-generator, Redis: all ready, 0 restarts; spread over 4 workers |
| Install hooks | done 2026-12-05 (revision 4, `deployed`): IAM registration, `db-seed` (farmer's master-data widgets, AWE callback), `sanity`, `fr-reporting-views`. CronJob `fr-reporting-views-refresh` (hourly) refreshes the views |
| Helper images | pinned by digest in `values/farmer.yaml` (the digests `latest` / `develop` had on 2026-12-03); db-seed's own `postgresql-client:latest` is written into the chart's template, not a value (upstream to fix) |

**Finished 2026-12-05** (the cluster serves the `<name>-oan.ati.gov.et` names since revision 3, 2026-12-04): after ATI's DNS records (and the Commons
IAM registrations) `install/farmer.sh` ran again (revision 4, `deployed`) ([HOSTS.md](HOSTS.md), "Switching the cluster"; the certificate is
already in place for those names). Every hook has `before-hook-creation` and the hook Job's
name carries the revision, so nothing has to be deleted first; the hooks run in order: IAM registration (5), db-seed
(10), sanity (25), reporting views (45).

## Chart

From oan-helm's **staging channel** (`repository/staging/`, Rancher repository `oan-staging`): promoted from
`1.0.2-develop.8` (source commit `a5eb792`), images pinned by digest inside the chart. Not the `oan-helm` repository's
`openg2p-farmer-registry` 1.0.0-dev.24 (6 Nov): farmer's chart moved to the farmer-registry repository (`helm/`) after it.

## Values ([values/farmer.yaml](values/farmer.yaml))

Every web address follows `global.baseDomain`. The chart writes them as `<name>.{{ .Values.global.baseDomain }}` and
evaluates them when it renders (`common.tplvalues.render`, i.e. `tpl`); [values/hosts/farmer.yaml](values/hosts/farmer.yaml)
(generated, [HOSTS.md](HOSTS.md)) makes each one `<name>-oan.<domain>`, so the pods get
`https://keycloak-oan.ati.gov.et` etc. `farmer.yaml` sets only what the chart cannot work out:

| Setting | Chart default (New Dev) | ATI |
|---|---|---|
| `gateway:` of the 5 routes (staffUi, staffApi, partnerApi, beneApi, idgenerator) | `istio-system/development` (not templated) | `istio-system/oan` |
| `global.minioHost`, staff UI `CSP_SRC_IMG` | `minio-farmer.<domain>` | `garage-oan.<domain>` (Garage; buckets `default`, `documents`, `templates` exist) |
| `analytics.dashboards.enabled` | true | false (no Superset on ATI; same as dev and staging) |
| `sampleApproverPassword.enabled` | true | false (no sample users) |
| database hosts | `commons-postgresql` everywhere | see Database |

Render check (domain.yaml + farmer.yaml, `helm lint` clean): 42 objects; routes `farmer-registry.`, `staff-farmer.`,
`partner-farmer.`, `idgenerator-farmer.oan.ati.gov.et` on `istio-system/oan` (2026-12-04: `farmer-registry-oan.`, ...
`.ati.gov.et`, HOSTS.md); no `development`, `minio-farmer`,
Superset or unevaluated template left.

## Database

The farmer databases live on the **registry server** (registry-db: primary .204, replica .203); `master_data`, `awe`
and `audit_manager` stay on **commons-db** (.206). One chart setting, `global.postgresqlHost`, names the host for the
registry database **and** `master_data` **and** `awe` in the same job (db-seed; also sanity and the reporting views), so
one name has to reach both servers. That name is the **database router** `db-router.db-proxy.svc.cluster.local:5432`
(ati-platform 0.5.0+):

- PgBouncer 1.25.2 (edoburu/pgbouncer, pinned by digest), 2 pods, **session mode**: it routes, it does not pool, so
  prepared statements, `SET`, advisory locks and `LISTEN` behave as on a direct connection. Pooling happens behind
  it, in PgBouncer on each database VM ([PGBOUNCER.md](PGBOUNCER.md)).
- It picks the server **by database name** (`dbRouter.databases`), then takes the path every app takes: HAProxy
  (each server's failover handling) -> PgBouncer on the VM -> PostgreSQL. A database not in the list is refused.
- Clients sign in with **their own** user and password. The router looks the user up on the server of the database
  asked for and passes the SCRAM sign-in through. **Superusers are refused** (the lookup excludes them). A password
  change on a server works at once, with nothing to update in the router.

**Every setting is a value** under `dbRouter` in [values/ati-platform.yaml](values/ati-platform.yaml) (defaults and the
full list: `charts/ati-platform/values.yaml`). A change is an edit there plus `install/ati-platform.sh` (or Rancher
Upgrade with the same edit); the pods roll one at a time. Nothing is edited by hand on the servers or in the cluster.

| To | Edit |
|---|---|
| add a registry | its databases under `databases`, e.g. `crop_registry: registry` |
| add a server | `servers.<name>: {host, port, adminSecret}`, after `install/db-admin-secret.sh <adminSecret> <reach the VM>` |
| change a PgBouncer setting | `pgbouncer.<PgBouncer's own name>` (e.g. `max_client_conn: 3000`); `<name>: null` removes a default |
| pool one database (transaction mode) | its long form: `farmer_registry: {server: registry, pool_mode: transaction, pool_size: 40}` |
| size / image | `replicas`, `resources`, `image` |

The chart fixes only what its own wiring needs (listen address and port, `auth_type`, `auth_file`, `auth_query`) and
refuses values that would break it (a database naming an unknown server, a per-database `host`, a fixed setting),
before anything is applied. It also makes the sign-in pieces itself, so there is no separate step:

- Secret `db-proxy/db-router-auth`: the password of role `pgbouncer_auth`, generated on the first install and kept;
- Job `db-proxy/db-router-setup`, after every install and upgrade: on each server, as `postgres` (password from the
  server's `adminSecret`), role `pgbouncer_auth` (LOGIN, nothing else) and function `pgbouncer.get_auth` (returns
  one non-superuser's stored SCRAM secret, callable only by that role). The password goes to the server only in a
  statement with statement logging and `pg_stat_statements` switched off for it. A missing `adminSecret` stops the
  install before anything is applied.

| Name in [values/farmer.yaml](values/farmer.yaml) | Host | Used by |
|---|---|---|
| `global.postgresqlHost` | `db-router.db-proxy` (the router) | db-seed (registry DB + master_data + awe), sanity, reporting views, id-generator, `COMMON_DB_HOSTNAME` |
| `global.registryDBHost` | `registry-db.db-proxy` (HAProxy → PgBouncer on the registry primary; `farmer_registry` transaction-pooled) | staff API, partner API, Celery (their registry DB); the two database-creation jobs, which sign in as the server's admin |
| chart default `commons-postgresql.commons` | commons-db (HAProxy → PgBouncer on .206) | the master-data settings |

Tested on 2026-12-01 and on 2026-12-02 for 0.5.0, and again on 2026-12-02 for 0.6.0 in front of HAProxy and the VMs'
PgBouncer ([PGBOUNCER.md](PGBOUNCER.md), "Tested"). The router's own tests, with Docker: two PostgreSQL 16 servers (every statement
logged; one with `pg_stat_statements`), the setup Job's script and the router's configuration exactly as the chart
renders them, read-only root filesystem, user 70:

| Test | Result |
|---|---|
| `farmer_registry_user` → `farmer_registry`; `master_data_user` → `master_data`; `awe_user` → `awe`; `audit_manager_user` → `audit_manager` | each reaches its own server |
| wrong password; a user against another server's database; a database not in the list | refused |
| `postgres` (superuser) through the router | refused ("no such user") |
| password changed on the server | new password works at once |
| asyncpg (incl. prepared statements), psycopg2, SQLAlchemy (both); `pg_isready` (db-seed's wait) | work |
| a database in the long form with `pool_mode: transaction` | works |
| setup Job: role + function on both servers; run again | both made; the re-run changes nothing |
| the router's password in either server's log, or in `pg_stat_statements` | not there. Control: with only statement logging switched off, `pg_stat_statements` **does** keep the password (the ATI servers load it), hence the Job also switches that off |

PgBouncer on the VMs: every PostgreSQL VM gets it, and every connection goes through it ([PGBOUNCER.md](PGBOUNCER.md)).
It looks every user up in PostgreSQL itself, so a new registry needs nothing on the VMs either; whether its database
is transaction-pooled is one line there.

## Secrets in namespace `farmer`

`install/farmer.sh` refuses to run while one is missing.

| Secret | From | Needed by |
|---|---|---|
| `registry-db-admin` (`postgres-password`) | registry primary VM, `/root/.openg2p/postgres-password` | the two database-creation jobs (required) |
| `commons-keycloak` | copy of commons | keycloak-init: the farmer client in Keycloak (required) |
| `master-data-db-user`, `awe-db-user` | copies of commons | db-seed (required); sanity |
| `commons-services-staff-portal` | copy of commons | the farmer APIs' service-account client (optional in the pods, but master data and partner calls fail without it) |
| `audit-manager`, `consent-manager` | copies of commons | sanity |
| `commons-minio`, `ecr-creds` | already there (commons-services credentials sync, ati-platform) | object store, image pulls |

The copies are re-applied on every run of `install/farmer-secrets.sh`; re-run it when a Commons Secret changes.
The chart generates `farmer-registry`, `farmer-registry-idgenerator`, `farmer-registry-staff-portal`,
`farmer-registry-awe-callback-hmac` and (`dciSigning`, below) `farmer-registry-dci-signing` itself.

## DCI response signing (for the Farmer reference of crop and livestock)

`dciSigning` is on in [values/farmer.yaml](values/farmer.yaml). On the first install or upgrade with it, the chart's
hook Job `farmer-registry-dci-signing` generates the partner API's RSA key into Secret `farmer-registry-dci-signing`
(`signing.p12`, `password`, `public-key.pem`, `kid`) and reuses it on every later run; the private key never appears
in values, logs or Git. The partner API mounts the Secret at `/etc/dci-signing` and signs its DCI search responses with
kid `farmer-registry-dci-rsa`. The public key is printed in the hook log and published in ConfigMap
`farmer-registry-dci-signing-public`; crop and livestock pin it as `farmerReference.sourcePublicKey`:

```sh
kubectl -n farmer get configmap farmer-registry-dci-signing-public -o jsonpath='{.data.public-key\.pem}'
```

Deleting the Secret makes the next run generate a new key, after which both pins must be updated.

## Before the install

1. **ATI's DNS + public certificate** (as for Commons; since 2026-12-04 the names are `<name>-oan.ati.gov.et`, which
   ATI's installed `*.ati.gov.et` certificate covers, so only DNS remains: HOSTS.md). The farmer services fetch
   tokens from `https://keycloak-oan.ati.gov.et/...` and use `https://garage-oan.ati.gov.et` as their S3 endpoint; the
   IAM registration after the install needs it too. Without it the install ends `failed` and the registry does not
   work.
2. The Commons IAM registrations re-run after that (COMMONS.md, "To finish").
3. ATI's ECR key can pull `eoan/farmer-registry/*` (Commons' images from the same registry already pull).
4. Worker disks: 36-56 % used with Commons only; the farmer images add several GB per node. Ask ATI to enlarge them.

### Checked 2026-12-03, before the install

| Item | State |
|---|---|
| Chart pin | `openg2p-farmer-registry` 1.0.2-staging.5 downloaded, sha256 matches `farmer-registry.chart` |
| Secrets (`install/farmer-secrets.sh`) | **done**: the 7 copies in `farmer` (key names and lengths printed only); `commons-minio` and `ecr-creds` were already there |
| `DRY=1 install/farmer.sh` | **passed**: the API server accepted all 41 objects (6 Deployments, 1 StatefulSet, 7 Jobs, 1 CronJob, 4 VirtualServices on `istio-system/oan`, ...); nothing applied |
| Database path | router `db-proxy/db-router` 2/2 ready |
| Private images | ATI's ECR key (`farmer/ecr-creds`) gets every farmer image's manifest by digest: 6 of 6 HTTP 200 |
| **DNS + certificate** (item 1) | **missing**: no record for `*.oan.ati.gov.et` on the nodes; Traefik still serves its default certificate. The install would end `failed` (IAM registration, token calls) |
| **Worker disk** (item 4) | **eased, still too small**: worker .108 was at 92 % of 28 GiB (kubelet could not free images: all in use). Cause: on 2026-12-02 ~09:00 UTC workers .109, .110 and .105 rebooted together; their Commons pods were recreated on .108 and .111 and Kubernetes never moves running pods back. **Rebalanced 2026-12-03**: .108 cordoned, its 12 Commons Deployments restarted (all moved to .109/.110, all ready, no volumes involved), uncordoned; kubelet then removed the unused images. After: .108 51 %, .109 65 %, .110 58 %, .105 48 %, .111 76 %. Farmer's own images are small (0.8 GB download, about 2 GB on disk). The 30 GB worker disks stay too small for every app (sizing sheet: 200 GB per worker; 100 GB minimum): ATI to enlarge them |
| Helper images on moving tags | the chart's defaults: `jbergknoff/postgresql-client:latest` (wait-for-database init container of staff API, partner API, Celery worker and beat, db-seed, id-generator) and `openg2p/postgres-init:develop` (the id-generator database Job). Overridable by values (`postgresCheckerInit.image`, `idgenerator.postgres-init.image`); to pin by digest in `values/farmer.yaml` before the install |

## Install order (step 1 done 2026-12-02; the farmer steps run 2026-12-03, see "Install result")

`CP` runs a command on a control-plane node; the command after the Secret name reaches the server's VM.

```sh
# 1. done 2026-12-02: PgBouncer on the VMs, ati-platform 0.6.1 (HAProxy -> PgBouncer, the router), checks, close-direct (PGBOUNCER.md)
# 2. then:
environments/ati/install/farmer-secrets.sh
DRY=1 environments/ati/install/farmer.sh          # server dry run: kinds and names only
environments/ati/install/farmer.sh
CHECK_FARMER=1 environments/ati/install/db-check.sh   # farmer_registry_user: 5432 + router -> registry-db-pri, 5433 -> registry-db-rep
```

A Rancher upgrade of ati-platform to 0.6.0 with the stored values does **not** add the router or switch HAProxy (their
settings are new in `values/ati-platform.yaml`); use the script the first time. Later router changes can go either way
(RANCHER.md).

## Later registries

Add their databases to `dbRouter.databases` (e.g. `livestock_registry: registry`) in
[values/ati-platform.yaml](values/ati-platform.yaml) and re-run `install/ati-platform.sh`: a values change, no new chart
version, no step on the servers. Their values files follow `farmer.yaml`.
