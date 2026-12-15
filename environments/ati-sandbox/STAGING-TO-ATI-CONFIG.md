# Staging → ATI (`oan-cluster`): configuration inventory

**Read-only inventory, 2026-11-30.** Nothing was installed, no cluster was contacted, no repo was changed. Secret values
were never read; only Secret and key **names** appear here.

| Source | What was used |
|---|---|
| oan-helm clone, `main` @ `bad4250` (2026-11-30 11:11 UTC) | `environments/staging/**`, `scripts/ci/deliver_staging*.sh`, `ci/jenkins/staging-commons.Jenkinsfile`, `addons/**`, `docs/**`. Paths below without a prefix are in this clone |
| Charts pulled and rendered with `helm template` + the staging values | `openg2p-commons-base` **2.3.4** (sha256 `734ebe01…` = the pin), `openg2p-commons-services` **1.0.0-dev.58**, `openg2p-farmer-registry` **1.0.0-staging.63**, `openg2p-cropsown-registry` **1.0.0-rc.553**, `openg2p-livestock-registry` **1.0.0-rc.484**, `openg2p-da-registry` **1.0.1-staging.1**, `farmer-registry-dashboard` 0.1.2, all `addons/*`. Written as `chart:<name>-<ver>/<file>:<line>` |
| Garage runbook | `Commons object store- MinIO to Garage migration (runbook, from the New Dev cutover of 20 Nov 2026).md` (cited as *runbook §n*) |
| openg2p-test (older charts, AWS) | `openg2p-test-env/INSTALL-RUNBOOK.md` steps 10, 11, C; `FARMER-INSTALL-FROM-RANCHER.md` (cited as *test-runbook*) |

Charts were pulled from their pinned repositories and rendered with `helm template` and the staging values (not kept in git).

## Most important findings

1. **Staging's PostgreSQL is the bundled Bitnami one inside `commons`**, and every registry points at
   `commons-postgresql.commons.svc.cluster.local` (16 places per registry file). On ATI the cheapest correct switch is
   `postgresql.enabled: false` plus an **ExternalName Service `commons/commons-postgresql` → `registry-db.db-proxy.svc.cluster.local`**
   (what openg2p-test did), so no registry value changes.
2. **Registries talk SQL directly to Commons databases through the same host key.** The registry db-seed Job uses
   `global.postgresqlHost` for the registry DB, `master_data` **and** `awe` (`chart:openg2p-farmer-registry-1.0.0-staging.63/charts/openg2p-registry/templates/db-seed/job.yaml:89-146`);
   Farmer's registrant-auth hook writes `mosip_esignet` on the same host. Putting Commons DBs on a different server
   than the registry DBs breaks these hooks unless patched. This decides the "where do Commons DBs go" question
   unless you accept a post-renderer.
3. **Staging's ECR pulls depend on the EC2 node IAM role** (`aws ecr get-login-password` with no credentials). Every
   built-in refresher (Commons addon, the four registries' `ecrPullSecret`, both dashboard charts) **fails its
   pre-install hook on ATI**. Turn them all off and use ATI's `ecr-creds`; several workloads run under their own
   ServiceAccounts, so the `default` ServiceAccount patch alone is not enough (§5.3).
4. **commons-services 1.0.0-dev.58 renders 3 ServiceMonitors** (eSignet, keymanager, mock identity). ATI has no
   Prometheus CRDs, so the install fails until `metrics.serviceMonitor.enabled: false` is set on those three.
5. **Garage on a fresh install needs the parts staging left off:** `objectStore.compatService.enabled: true` (ODK's
   backend init container waits for `commons-minio:9000`, which nothing else provides once MinIO is gone), the public
   route, credentials sync + its RBAC, and a real layout capacity (the init Job assigns 1 GB).
6. **Pods call public hostnames** (Keycloak token URLs and issuers in ~170 env vars, the Garage host for S3, partner APIs from the
   aggregation catalog). ATI pods must resolve `*.<ati-domain>` and trust its TLS certificate from inside the cluster.
7. **Fresh-install ordering traps:** `aggregationStaffGrant.users: [nina.patel]` and the dashboards'/messaging
   `grantUsers` fail if those Keycloak users don't exist yet; they are created by the **registry** charts. Install the
   registries first or start with empty lists. `master-data.geoSeed.load.geo` must be `true` on the first install.
8. **Many hand-made Secrets and aliases** exist only on staging (cross-namespace copies of `commons-keycloak`,
   `awe-db-user`, `master-data-db-user`, `master-data`, `commons-services-staff-portal`, `commons-postgresql`; lookup
   keys; `commons-services-awe` ExternalNames). They are listed in §5.6–5.7.

---

## 1. Releases in install order

Staging order is the Jenkins job `ci/jenkins/staging-commons.Jenkinsfile:55-131` (Commons) plus separate registry
jobs (`docs/release/environments.md:116-125`). "Prereq" = applied once by cluster-admin before the release.

| # | Release / ns | Chart @ pin, source | Staging values | Secret values outside git (names only) | Prereq (cluster-scoped / cross-ns) | Creates, that later releases need |
|---|---|---|---|---|---|---|
| 0 | — | — | `environments/staging/ingress/gateway.yaml` (Gateway `istio-system/staging`) | — | Istio; namespaces `commons farmer crop live da-registry` | The gateway every `gateway:` key names |
| 1 | `commons-ecr-pull-secret` / commons | `addons/commons-ecr-pull-secret` 0.1.0 (in repo); `scripts/ci/deliver_staging_commons_ecr_pull_secret.sh` | `values/commons-ecr-pull-secret.yaml:4-5` | none (uses node IAM role) | `rbac/commons-deployer-rbac.yaml` (Jenkins deployer SA) | Secret `commons/ecr-pull-secret` + CronJob refresher |
| 2 | `commons` / commons | `openg2p-commons-base` **2.3.4** from `https://openg2p.github.io/openg2p-helm`, pin + sha in `commons-base.chart:1`; `deliver_staging_commons_base.sh` | **saved values dump** (not in git) + `values/commons-base.yaml` with `--reuse-values` (`deliver_staging_commons_base.sh:10-13,53-55`) | the saved dump holds the passwords; not reproducible from git (`docs/release/environments.md:150-154`) | `rbac/commons-deployer-garage-rbac.yaml` (get on Garage's ClusterRole/Binding). Chart itself creates **ClusterRole `manage-crds-commons-commons` + ClusterRoleBinding** (`chart:…garage/templates/clusterrole.yaml`) and Garage creates CRD `garagenodes.deuxfleurs.fr` at runtime (`kubernetes_discovery`, skip_crd false) → needs cluster-admin | PostgreSQL (staging), Keycloak + Secret `commons-keycloak` (`admin-password`), realms `master`,`staff`, Redis `commons-redis-master` + `commons-redis-auth`, Kafka `commons-kafka:9092`, SoftHSM, Garage + Secret `commons-minio`, 6 DBs + their user Secrets, Gateway `commons/commons-keycloak`, kafka-ui |
| 3 | `commons-postgres-superuser-rotation` / commons | `addons/commons-postgres-superuser-rotation` 0.1.0 | `values/commons-postgres-superuser-rotation.yaml:5-14` | none (generated in-Job) | `rbac/commons-postgres-superuser-copies-rbac.yaml` (get/patch `commons-postgresql` in crop, live, farmer, da-registry) | New superuser password in `commons/commons-postgresql` + 4 copies |
| 4 | `commons-services` / commons | oan-helm `openg2p-commons-services` **1.0.0-dev.58** (`commons-services.chart:1`), archive `repository/openg2p-commons-services-1.0.0-dev.58.tgz` = Helm repo `https://raw.githubusercontent.com/Centre-for-Open-Societal-Systems/oan-helm/main/repository`; `deliver_staging_commons.sh` (`--reset-values --atomic`) | `values/commons-services.yaml` + Jenkins file `staging-commons-secret-values` | `keymanager.p12KeystorePass`, `odk-central.odk-central-enketo.enketoSecret`, `…enketoLessSecret` (`docs/release/environments.md:184-197`; `deliver_staging_commons.sh:9-10`) | `rbac/object-store-credentials-rbac.yaml` (create/get/patch `commons-minio` in 4 registry ns). Hand Secrets in commons (§5.6) | 6 more DBs; Keycloak clients incl. `commons-services-staff-portal`, `registry-connector(-ui)`; IAM, PM, AWE, Master Data, Consent, WebSub, ODK, eSignet + mock, keymanager, aggregation API; Garage public route; `commons-minio` copies in registry ns |
| 5 | `commons-partners` / commons | `addons/commons-partners` 0.1.0 | `values/commons-partners.yaml:5-25` | none | — | Partner `PARTNER_STAFF_PORTAL` in Partner Management (registry file imports need it) |
| 6 | ClusterRepo `oan-staging` | `rancher/oan-staging-clusterrepo.yaml` (kubectl apply) | — | — | `rbac/commons-deployer-rancher-repo-rbac.yaml` | Rancher catalog of `repository/staging/` |
| 7 | `oan-dashboards` / commons | `addons/oan-dashboards` 0.1.0 | `values/oan-dashboards.yaml` | none | — | Shared dashboard; reads the 3 registry dashboard APIs |
| 8 | `oan-messaging` / commons | `addons/oan-messaging` 0.1.0 | `values/oan-messaging.yaml` | none (its `init-secrets` hook generates them, `docs/oan-messaging.md:10-19`) | — | DB `oan_messaging`, Keycloak client `oan-messaging-ui` |
| 9 | `farmer-registry` / farmer | `openg2p-farmer-registry` **1.0.0-staging.63** (`repository/staging/`), platform `openg2p-registry` 1.2.2-rc.625; Farmer's own pipeline (`docs/release/environments.md:118`) | `values/farmer.yaml` (+ any layers/post-renderer the Farmer repo's pipeline adds: **not visible in oan-helm**) | none in oan-helm | hand Secrets + alias in farmer (§5.6–5.7) | DBs `farmer_registry`, `farmer_registry_idgenerator`; client `farmer-registry-staff-portal`; staff users `alex.carter`, `nina.patel`; dashboard API |
| 10 | `cropsown-registry` / crop | **1.0.0-rc.553** (platform 1.2.2-rc.614); `deliver_staging.sh` (promote + `--reset-values`) | `values/cropsown.yaml` (+ registry repo layers, not visible) | — | `rbac/registry-deployer-rbac.yaml`, `rbac/connector-definitions-rbac.yaml` (both tied to SA `live/livestock-ci`) | DBs `cropsown_registry(_idgenerator)` |
| 11 | `livestock-registry` / live | **1.0.0-rc.484** (platform rc.614); `deliver_staging.sh` | `values/livestock.yaml` | — | same as 10 | DBs `livestock_registry(_idgenerator)` |
| 12 | `da-registry` / da-registry | **1.0.1-staging.1** (platform rc.614); `deliver_staging.sh` | `values/da.yaml` | — | same as 10 | DBs `da_registry(_idgenerator)`; ExternalName `commons-services-awe` (chart `commonsServiceAliases`) |
| 13 | `farmer-connector-credentials`, `farmer-registry-connector` / farmer | `addons/farmer-connector-credentials`, `addons/farmer-connector` 0.1.0; `deliver_staging_farmer_connector.sh` | `values/farmer-connector-credentials.yaml`, `values/farmer-connector.yaml` (images overridden by the Farmer pipeline) | generated once by the credentials chart | — | DB `farmer_connector_v2`; Secrets `farmer-connector-v2-staging-db`, `…-signing`; partner `farmer-partner` |
| 14 | `farmer-/cropsown-/livestock-registry-dashboard` | `repository/*-registry-dashboard-0.1.2.tgz`; `deliver_staging_dashboards.sh:14-17` | `values/*-dashboard.yaml` | — | `commons-keycloak` copy in each ns | Keycloak clients + IAM tiles |
| — | `cropsown-connector`, `livestock-connector` | from the registry repos (`docs/release/environments.md:37-41`), **not in oan-helm** | — | — | — | Out of scope of this inventory |

Delivery notes that matter for ATI:

- Base release: `--reuse-values` over a dump that cannot be rebuilt from git. ATI is a **fresh `helm install`** of 2.3.4
  defaults + an ATI overlay, so the overlay must carry everything (§7). After that, the same script works.
- Services: `--reset-values` plus a guard that every saved key is set by the two files (`scripts/ci/commons_values_guard.py`,
  `commons-services.retired-keys`). First install has no saved values, so the guard is a no-op.
- All of this is Jenkins-on-AWS (`agent { label 'oan-ci-deploy' }`, `staging-commons.Jenkinsfile:15`). Whether that agent can reach ATI's API server is unknown; assume manual `helm` from a control-plane node.

---

## 2. Database

### 2.1 Every database staging creates

Owner: **C** = Commons, **R** = registry side. All are created by a `postgres-init` style Job that logs in as
`postgres` (superuser) with Secret `commons-postgresql` / key `postgres-password` **in its own namespace**.

| DB | Role | Owner | Created by (release → Job) | Password Secret (ns/name → key) | Extension |
|---|---|---|---|---|---|
| `keycloak` | `keycloakuser` | C | commons → `commons-postgres-init-keycloak` | commons/`keycloak-db-user` → `keycloak-db-user-password` | — |
| `odkdb` | `odkuser` | C | commons → `…-odkdb` | commons/`odk-db-user` | — |
| `mosip_keymgr` | `keymgruser` | C | commons → `…-mosip-keymgr`; schema by keymanager init container (MOSIP scripts, `SU_USER=postgres`, clones `github.com/mosip/keymanager`) | commons/`keymgr-db-user` | — |
| `mosip_esignet` | `esignetuser` | C | commons → `…-mosip-esignet`; schema by `commons-services-esignet-schema-init-*` (MOSIP `deploy.sh`, guarded; `docs/commons-upgrades.md:70-82`) | commons/`esignet-db-user` | — |
| `mosip_mockidentitysystem` | `mockidsystemuser` | C | commons → `…-mosip-mockidentitysystem`; schema by `…-mock-identity-system-schema-init-*` | commons/`mockid-db-user` | — |
| `superset` | `superset` | C | commons → `…-superset` (created although Superset is off) | commons/`superset-db-user` | — |
| `master_data` | `master_data_user` | C | commons-services → `commons-services-postgres-init-master-data` | commons/`master-data-db-user` → `master-data-db-user-password` | **pg_trgm** |
| `awe` | `awe_user` | C | commons-services → `…-awe-pg-init-awe` | commons/`awe-db-user` → `awe-db-user-password` | **pg_trgm** |
| `iam` | `iam_user` | C | commons-services → `…-iam-pg-init-iam` | commons/`iam` → `iam-db-user` | — |
| `audit_manager` | `audit_manager_user` | C | commons-services → `…-audit-pg-init-audit-manager` | commons/`audit-manager` → `audit-manager-db-user` | — |
| `partner_management` | `partner_management_user` | C | commons-services → `…-pm-pg-init-partner-management` (+ pre-upgrade `db-password-sync`) | commons/`partner-management-db` → `partner-management-db-user` | — |
| `consent_manager` | `consent_manager_user` | C | commons-services → `…-cm-pg-init-consent-manager` | commons/`consent-manager-db` → `consent-manager-db-user` | — |
| `oan_messaging` | `oan_msg_owner`, `oan_msg_runtime` | C | oan-messaging → `oan-messaging-db-init` (pre-install hook, superuser) | commons/`oan-messaging-database` | — |
| `farmer_registry` | `farmer_registry_user` | R | farmer-registry → `farmer-registry-postgres-init-farmer-registry` | farmer/`farmer-registry` → `farmer-registry-db-user` | **pg_trgm** |
| `farmer_registry_idgenerator` | `…_user` | R | farmer-registry → `…-idgen-pg-init-…` | farmer/`farmer-registry-idgenerator` | — |
| `cropsown_registry`, `cropsown_registry_idgenerator` | `…_user` | R | cropsown-registry, same two Jobs | crop/`cropsown-registry`, `cropsown-registry-idgenerator` | pg_trgm (registry DB) |
| `livestock_registry`, `livestock_registry_idgenerator` | `…_user` | R | livestock-registry | live/… | pg_trgm |
| `da_registry`, `da_registry_idgenerator` | `…_user` | R | da-registry | da-registry/… | pg_trgm |
| `farmer_connector_v2` | `farmer_connector_v2_user` | R | farmer-registry-connector → `…-postgres-init-farmer-connector-v2` | farmer/`farmer-connector-v2-staging-db` → `password` | — |

Totals: **Commons 13 databases / 14 roles**; registries **9 databases / 9 roles** (plus whatever the crop/livestock
connectors create; not in oan-helm). **No PostGIS** anywhere in the rendered charts or chart sources; only `pg_trgm`
(ships in the Ubuntu `postgresql-16` package's contrib). Nothing consumes logical replication (the bundled PG's
`wal_level = logical` in `chart:openg2p-commons-base-2.3.4/values.yaml:128-132` is unused by these releases).

### 2.2 Keys that point a release at PostgreSQL

| Release | Host / port keys | Superuser Secret keys | Notes |
|---|---|---|---|
| commons (base 2.3.4) | `global.postgresqlHost` (default `{{Release}}-postgresql`, `values.yaml:30`); `keycloak.externalDatabase.host/port` (`:788-794`, templated from the global); `postgres-init.postgresql.host/port` (`:175-179`) | `global.postgresqlSecret` (default `commons-postgresql`), `global.postgresqlSecretKey` (`postgres-password`) (`:51-52`) | **External PG is supported**: `postgresql.enabled: false` + pre-created superuser Secret (`values.yaml:31-50`). With it off, no `commons-postgresql` Service or Secret is rendered (checked by rendering) |
| commons-services dev.58 | `global.postgresqlHost: commons-postgresql` (`values.yaml:67`, **not overridden on staging**), passed to every subchart (`postgresqlInstallationName`, `*.postgres-init.postgresql.host`, `iamBenePortalApi.db.hostname`, `iamLoginProviderIssuerSync.db.hostname`) | `global.postgresqlSecret/Key` (`:68-69`); `keymanager.postgresInit.envVarsFrom.SU_USER_PWD` | Port 5432 fixed in subcharts |
| registries (×4) | `global.postgresqlHost` + `registry.postgres-init.postgresql.host` + `registry.idgenerator.postgres-init.postgresql.host` + ~12 `*_DB_HOSTNAME` env vars (e.g. `farmer.yaml:13,53,57,96,106,110-111,123,130,134,145,156,159,163,166-167`) | `registry.postgres-init.postgresql.existingSecret: commons-postgresql` (`chart:…/charts/openg2p-registry/values.yaml:371-377`), read **in the registry namespace** | Livestock reporting has its own `reporting.db.host` / `reporting.masterData.host` (`chart:openg2p-livestock-registry-1.0.0-rc.484/values.yaml:263-277`, empty = default) |
| farmer connector | `global.postgresqlHost`, `global.postgresqlPort` (`farmer-connector.yaml:19-20`) | `postgres-init.postgresql.existingSecret: commons-postgresql` (`addons/farmer-connector/values.yaml:136-137`) | |
| oan-messaging | `postgres.host: commons-postgresql` (`addons/oan-messaging/values.yaml:14`) | `postgres.superuserSecret` (`:15`) | Short name: resolves only in `commons` |
| superuser rotation | `postgres.host/port/user/secret` (`addons/commons-postgres-superuser-rotation/values.yaml:7-13`) | — | §2.6 |

**Recommended switch for ATI** (matches openg2p-test steps 10/C): `postgresql.enabled: false`; ExternalName
`commons/commons-postgresql` → `registry-db.db-proxy.svc.cluster.local`; Secret `commons-postgresql`
(`postgres-password`) in commons **and** a copy in farmer, crop, live, da-registry. Every host key above then works
unchanged, including the short name `commons-postgresql` used inside `commons`. (Alternative: set every host key to
`registry-db.db-proxy.svc.cluster.local`: ~70 keys across 7 files.)

### 2.3 Cross-database access from the registries (constrains where Commons DBs go)

| Who (namespace) | Reaches | Through which key | Can it be pointed elsewhere by values? |
|---|---|---|---|
| registry `db-seed` hook (all 4) | registry DB, **`master_data`**, **`awe`** | one key: `global.postgresqlHost` → `PGHOST`, `REGISTRY_PGHOST`, `MD_PGHOST`, `AWE_PGHOST` (`chart:…openg2p-registry/templates/db-seed/job.yaml:89-146`, platform rc.614 and rc.625 alike) | **No** (no separate key; `dbSeed.envVars` is not rendered either, `docs/staging-urls.md:92-99`) |
| farmer `registrant-auth` hook | `farmer_registry` **and** `mosip_esignet` (as `postgres`) | `PGHOST` from `global.postgresqlHost` | No |
| DA celery worker, DA db-seed | `master_data` (Secret `master-data` / `master-data-db-user`) | `REGISTRY_CELERY_WORKERS_MASTER_DATA_DB_HOSTNAME` (`da.yaml:160`) | Yes (env), but db-seed no |
| Livestock reporting views Job + CronJob | `master_data` | `reporting.masterData.host` | Yes |
| Staff/partner APIs, Celery (all) | `master_data` host set via `*_MASTER_DATA_DB_HOSTNAME` | env vars | Yes |

So: **if Commons DBs live on a different server from the registry DBs, the db-seed and registrant-auth hooks fail**
unless a post-renderer rewrites them. The only no-patch layouts are (a) Commons DBs on `registry-db-pri` with the
registries, or (b) a second server that holds Commons **and** registry DBs. PgBouncer routing by database name could
hide two servers behind one host, but postgres-init's `CREATE DATABASE` as `postgres` through PgBouncer is not verified.

### 2.4 Superuser assumptions

- Every `postgres-init` Job (base, services, registries, connector), keymanager's init container, the MOSIP schema
  Jobs, `oan-messaging-db-init`, farmer `registrant-auth` and the rotation Job sign in as **`postgres`**. The scripts
  live inside images (`openg2p/postgres-init:1.2.0`, `mosipid/postgres-init:*`): whether a non-superuser role with
  `CREATEDB CREATEROLE` would do is **not determinable** from the charts. MOSIP's `deploy.sh` drops/creates databases
  and roles (`docs/commons-upgrades.md:70-82`), which needs at least ownership.
- The superuser password ends up in Secret `commons-postgresql` in **5 namespaces** (commons + 4 registries). ATI's
  DB-SETUP keeps it at `/root/.openg2p/postgres-password` on registry-db-pri only; pushing it into Kubernetes is a
  decision (see §6, item 3).

### 2.5 Connections (for `max_connections 300`)

| Source | Evidence | Figure |
|---|---|---|
| Measured, openg2p-test (Commons without ODK/aggregation/portal + farmer, idle) | test-runbook `INSTALL-RUNBOOK.md:1214,1286` | **63 of 300** in use: Commons **34**, farmer **20** |
| Python pools set in rendered env | registry staff + partner API: 3 workers × (pool 5 + overflow 10); Celery worker/beat: 5 + 10 per process; IAM staff API, Master Data API: 5 + 10 per process; dashboard APIs: max 5; oan-messaging api 5, worker 5, receipts 2 | per registry ceiling ≈ 45 + 45 + 15 + 5 + **15 × Celery processes** |
| Celery processes | No concurrency set by the chart. Celery defaults to one process per CPU it sees; openg2p-test's 16-vCPU node ran 16, idled at 3.2 GB and was OOM-killed 115 times in 9 h (test-runbook `:1921-1922`) | **ATI workers are 32 vCPU → 32 processes per worker pod** unless capped: ceiling up to 480 connections from one pod, and the 2560Mi limit was OOM-killed at 16 processes on openg2p-test |
| Keycloak, Java services | not set in values; Keycloak's own default pool max is 100; MOSIP services use their defaults | unknown, bounded by load |

Plan on **~35 idle connections for Commons and ~20 per registry** (~115 total idle), and cap Celery concurrency
(`registry.celeryWorker.args`/`command` are templated: `chart:…openg2p-registry/templates/celery-worker/deployment.yaml:92-96`).
Every connection goes through PgBouncer on the database VM (ATI `PGBOUNCER.md`, prepared 2026-12-02): no per-role or
per-database step there, and `farmer_registry` is transaction-pooled, so the Celery ceiling above lands on at most 60
PostgreSQL connections.

### 2.6 Staging's superuser rotation, and what it needs

`addons/commons-postgres-superuser-rotation` (`docs/commons-postgres-superuser-rotation.md`): a Job that runs only for
a new `rotation.id` (`values/commons-postgres-superuser-rotation.yaml:5-6`); `prepare` stores a generated password in
Secret `commons-postgres-superuser-rotation-pending`; `apply` runs `ALTER ROLE postgres` via `psql` to
`commons-postgresql.commons.svc.cluster.local:5432` with the current Secret; `publish` writes `commons/commons-postgresql`
and the copies in `copyTo: [crop, live, farmer, da-registry]` (`:10`), records the id in ConfigMap
`commons-postgres-superuser-rotation-record`, restarts `commons-services-keymanager` (`:12-14`). Needs
`rbac/commons-postgres-superuser-copies-rbac.yaml`, images `docker.io/alpine/k8s` and `docker.io/openg2p/postgresql`.

On ATI the superuser belongs to the VM: a rotation from Kubernetes would leave `/root/.openg2p/postgres-password`
(and anything else on the VM using it) stale. Leave `rotation.id` empty (no-op) or don't install the chart; rotate on
the VM and re-push the Secret copies.

---

## 3. Object store (Garage)

### 3.1 commons-base 2.3.4 settings

| Key (default in `chart:openg2p-commons-base-2.3.4/values.yaml`) | Default | Staging (`values/commons-base.yaml`) | ATI |
|---|---|---|---|
| `garage.enabled` (`:351`) | true | true (`:50`) | true |
| `minio.enabled` (`:259`) | **false** | **true**, kept as rollback (`:32-39`) | **false** (drop the whole `minio:` block) |
| `garage.garage.replicationFactor` / `deployment.replicaCount` (`:353,364`) | "1" / 1 | same | same (Harvester replicates the volume) |
| `garage.garage.s3.api.region` (`:356`) | us-east-1 | same | same (clients sign for us-east-1) |
| `garage.persistence.data.size` / `meta.size` (`:359-362`) | 16Gi / 1Gi | 16Gi / 1Gi | **decide** (§6). RWO `volumeClaimTemplates` |
| `garage.persistence.{data,meta}.storageClass` | unset → default class (`chart:…garage/templates/workload.yaml:130-146`) | unset | `harvester` (the default anyway) |
| `global.garageHostname` (`:24`) | `garage.<baseDomain>` | `garage.qa.oanstaging.com` (`:12`) | `garage.<ati-domain>`; only used by the base chart's own route, which is bound to gateway `internal` (hard-coded, `templates/garage/virtualservice.yaml:5`) and so carries no traffic |
| Engine, image | lmdb, `dxflrs/amd64_garage:v2.2.0` | same | same |

Init Job `commons-garage-init-<revision>` (`templates/garage/init-job.yaml`), a regular Job, not a hook:

- Image **`bitnami/kubectl:latest`** (`:20`). Check that tag still pulls on ATI before install (ATI's ECR doc found
  Bitnami's versioned kubectl tags gone).
- Layout: assigns the node **`-z zone1 -c 1G`** once (`:35-42`); later runs skip it. Raise by hand after install
  (`garage layout assign -c <size>` + `layout apply`), *runbook §6.7*.
- Buckets (`:81`): `odk-central default documents templates import-files export-files openg2p-geo novu consent-evidence`.
  Read-write key `garage-key` on all; read-only key `garage-readonly-key` on `default documents templates export-files` (`:93-96`).
- Writes Secret **`commons/commons-minio`**: `root-user`, `root-password`, `readonly-user`, `readonly-password` (`:101-107`).
- Not created: `a2c-webhook` (Consent Manager OTP bucket on New Dev), any per-service key (*runbook §2, §6.9*).

### 3.2 commons-services `objectStore` block (`chart:openg2p-commons-services-1.0.0-dev.58/values.yaml:1531-1559`)

| Key | Default | Staging (`values/commons-services.yaml:571-580`) | ATI |
|---|---|---|---|
| `objectStore.enabled` | false | true | true |
| `objectStore.service` / `port` | `commons-garage` / 3900 | default | default |
| `objectStore.route.enabled`, `hosts`, `gateway` | false, [], "" | true, `[garage.qa.oanstaging.com]`, `istio-system/staging` | true, `[garage.<ati-domain>]`, `istio-system/<ati gateway>`. Renders VS `commons-services-object-store-api` → `commons-garage:3900` with `x-forwarded-proto: https` (`templates/object-store/virtualservice.yaml`) |
| `objectStore.compatService.enabled` | false | **false** (MinIO still owns `commons-minio:9000`) | **true**: Service `commons-minio:9000 → Garage 3900` (`templates/object-store/compat-service.yaml`) |
| `objectStore.credentialsSync.enabled`, `namespaces`, `image` | false, [], `docker.io/alpine:3.20` | true, `[farmer, crop, live, da-registry]` | same. Post-install/upgrade hook; runs `apk add curl jq` (needs Alpine mirror egress) and server-side-applies `commons-minio` into each ns (`templates/object-store/credentials-sync.yaml:57,76-93`) |
| `objectStore.restore.*` | off; hostPath `/var/lib/oan-aggregation-development/...` | off | off (fresh install, no data) |

RBAC: `rbac/object-store-credentials-rbac.yaml` (Role + RoleBinding `commons-services-object-store-credentials` in
farmer, crop, live, da-registry: `create` secrets, `get/patch` on `commons-minio`). Same four namespaces exist on ATI,
so it applies **as-is**, before commons-services.

### 3.3 Every consumer and its key

| Consumer | Key (staging line) | Staging value | ATI value |
|---|---|---|---|
| Master Data geo-seed | `master-data.geoSeed.objectStore.endpoint` (`commons-services.yaml:70-71`) | `http://commons-garage:3900` | same |
| Master Data API boundary store | `master-data.masterDataAPI.catalogue.boundaryStore.endpoint` (`:93-95`) | same | same |
| ODK Central backend | `odk-central.s3ServerUrl` (`:102`) | `https://garage.qa.oanstaging.com` | `https://garage.<ati-domain>` (**public**: ODK answers downloads with a 307 presigned for this host, *runbook §6.11*) |
| ODK bucket | `odk-central.s3BucketName` (`:104`) | `odk-central` | same (subchart default `odk-central-blobs` doesn't exist, *runbook §6.8*) |
| ODK Enketo init | `odk-central.odk-central-enketo.initContainers` (`:105-117`) | waits for `commons-garage 3900` | same |
| ODK backend init | **not overridden**: chart default waits for `commons-minio 9000` (`chart:…commons-services…/values.yaml:205-213`; rendered `wait-for-minio`) | works because MinIO is there | needs `compatService.enabled: true` (or override `odk-central.backend.initContainers`) |
| ODK backend keys | Secret `commons-minio` `root-user/root-password` (rendered env `S3_ACCESS_KEY/S3_SECRET_KEY`) | | same |
| Consent Manager OTP copy | chart default `CONSENT_MANAGER_OTP_PUBLISH_ENDPOINT_URL=http://commons-garage.commons.svc.cluster.local:3900`, bucket `a2c-webhook` (`chart values.yaml:777-782`) | **overridden to AWS S3** ap-south-1, keys in Secret `consent-manager-otp-dev` (`commons-services.yaml:258-262`) | decide (§6): Garage (create bucket + key) / AWS / `CONSENT_MANAGER_OTP_PUBLISH_ENABLED: 'false'` |
| IAM tile for MinIO console | `openg2p-iam-service.global.minioApplicationUrl` (`:142`) | `https://minio-console.qa…` | `''` (*runbook §6.10*) |
| Registries ×4 | `global.minioHost`, `global.minioSecure` (`farmer.yaml:14-15`, `cropsown.yaml:13-14`, `livestock.yaml:13-14`, `da.yaml:12-13`) | `garage.qa.oanstaging.com`, true | `garage.<ati-domain>`, true. Used server-side too (`*_MINIO_ENDPOINT`), so pods must reach it |
| Registry UI CSP | `registry.staffUi.envVars.CSP_SRC_IMG` (`farmer.yaml:77`, `cropsown.yaml:69`, `livestock.yaml:69`) | includes `https://garage.qa…` | `https://garage.<ati-domain>` |
| Registry keys | Secret `commons-minio` in each registry ns (`chart:…openg2p-registry/values.yaml:21-25`) | synced | synced |
| Registry buckets | fixed `default`, `templates`, `documents` (`:39-44`) | | created by the init Job |
| Crop partner API | addresses `commons-minio:9000` by name (*runbook §3*; not visible in values) | MinIO | compat Service |
| Novu | `novu.*` | disabled (`commons-base.yaml:64-65`) | keep disabled |

### 3.4 Runbook pitfalls that still apply to a fresh install

- §6.7 capacity: raise the 1 GB layout; Garage advises local disk for metadata (ATI: Harvester block volume).
- §6.8 and §6.11: set ODK's bucket and public host **before** any form upload.
- §6.9: only `commons-minio`'s two keys exist; any service-specific key/bucket (e.g. `a2c-webhook`) is manual.
- §6.10: blank `minioApplicationUrl`.
- §6.1/6.4: route and gateway must be ATI's; cross-namespace Roles go in the env RBAC file.
- §7 checks: unsigned `curl https://garage.<ati-domain>` → **403** (404 = route missing); same `root-user` hash in all 5 namespaces.

---

## 4. Hostnames, gateways, TLS

### 4.1 Gateway objects

| Gateway | Where defined | Hosts / port | ATI |
|---|---|---|---|
| `istio-system/staging` | `ingress/gateway.yaml:2-23` | `*.qa.oanstaging.com`, `*.oanstaging.com`; 8080 HTTP; selector `istio: ingressgateway` | new `istio-system/<name>` with `*.<ati-domain>` on 8080 (ATI's gateway pods select `istio: ingressgateway`, Service 80→8080 / NodePort 30080) |
| `commons/commons-keycloak` | created by commons-base, **hard-coded** (`chart:…commons-base…/templates/keycloak/gateway.yaml`) | `keycloak.<global.baseDomain>`, 8080 HTTP2 | automatic; follows `global.baseDomain`. No values key for its gateway. Exposes the whole Keycloak incl. `/admin` and the master realm unless the outer proxy blocks it (openg2p-test kept them VPN-only: test-runbook `:1209`) |
| `commons/internal` | referenced by the base chart's Garage VS (`templates/garage/virtualservice.yaml:5`) | — | doesn't exist on staging or ATI; harmless |

### 4.2 Public hostnames (staging → ATI)

Every host becomes `<same label>.<ati-domain>`. "Routed by" = the VirtualService that serves it (from the renders;
`endpoints.yaml:55-307` is the live staging reading).

| Host label | Routed by (release / VS) | Notes |
|---|---|---|
| `keycloak` | commons / `commons-keycloak` | issuer `https://keycloak.<domain>/realms/staff` everywhere |
| `kafka` | commons / `commons-kafka-ui` | `global.kafkaUiHostname` (`commons-base.yaml:9`); signs in through staff realm |
| `staff-iam` | commons-services / `iam-staff-portal-api` **and** `pm-staff-portal-api` | two VS on one host (upstream `staffPortalApiHostname` clash) |
| `agent-iam`, `iam-staff-ui`, `staff-portal`, `awe`, `master-data`, `master-data-ui`, `auditmanager`, `partner-management`, `partner-management-partner-api`, `consent-manager`, `consent-manager-partner`, `consent-partner-portal`, `aggregation`, `odk-central`, `esignet` (oidc-ui + mock identity), `bene-iam`, `garage` | commons-services | |
| `bene-portal` | **no VS in these charts** | only `iamBenePortalApi.loginProvider.defaultRedirectUri` (`commons-services.yaml:532`) |
| `farmer-registry`, `staff-farmer`, `partner-farmer`, `idgenerator-farmer` | farmer-registry | |
| `crop-registry`, `staff-crop`, `partner-crop`, `idgenerator-crop` | cropsown-registry | live staging uses `staff-crop-registry`/`partner-crop-registry` (drift, `docs/release/environments.md:80-83`) |
| `livestock-registry`, `staff-livestock`, `partner-livestock`, `idgenerator-livestock` | livestock-registry | |
| `da-registry`, `staff-da-registry`, `partner-da-registry`, `idgenerator-da` | da-registry | |
| `connector-farmer-registry` | farmer-registry-connector | `connector-cropsown-registry`, `connector-livestock-registry` come from the registry repos |
| `farmer-registry-dashboard`, `cropsown-registry-dashboard`, `livestock-registry-dashboard` | dashboard releases | |
| `oan-dashboard` | oan-dashboards (private ingress) | |
| `messaging` | oan-messaging UI | |
| `oan-messaging` | oan-messaging API, bound to **`istio-system/development`** because staging never sets `api.gateway` (`addons/oan-messaging/values.yaml:55-56`) | set `api.gateway` on ATI, or keep it unrouted |

Drop on ATI (staging-only): `minio`, `minio-console`, `minio-farmer`, apex `qa.oanstaging.com`, the `*-registry`
aliases for staff/partner, `connector-livestock`, `livestock-dashboard`, `partner-management-staff-portal-api`.

**Staging file drift worth not copying:** `ingress/certificate-names.txt` lacks `garage` and `messaging` although both
are routed (compared against the rendered VS hosts). ATI's certificate list should be generated from the rendered hosts.

### 4.3 Every `gateway:` key that must name the ATI Gateway

All are `istio-system/staging` today.

| File | Keys (line) |
|---|---|
| `values/commons-base.yaml` | `kafkaUi.istio.virtualservice.gateway` (44); `minio.istio.virtualservice.gateway` (39) → drop with MinIO |
| `values/commons-services.yaml` (28) | `superset…` (38), `openg2p-inji-certify…` (43), `master-data.masterDataUi…` (90), `master-data.masterDataAPI…` (98), `odk-central…` (123), `esignet…` (128), `esignet.oidcUi…` (132), `mock-identity-system…` (137), `openg2p-iam-service.iamStaffUi…` (156), `.iamStaffPortalApi…` (160), `.iamAgentPortalApi…` (164), `openg2p-staff-portal-ui.staffPortalUi…` (172), `openg2p-audit-manager.auditManager…` (179), `partner-management.staffPortalUi…` (190), `.staffPortalApi…` (194), `.partnerApi…` (198), `openg2p-consent-manager.extraApis[0/1].istio.virtualservice.gateway` (222, 241: the whole list must be restated), `.consentManagerApi…` (270), `.ui…` (278), `keymanager…` (287, Istio off), `openg2p-awe…` (291), `aggregation-api.virtualService.gateway` (301), `aggregationApi.virtualService.gateway` (495, dead key in dev.58), `consentPartnerPortal.virtualService.gateway` (503), `iamBenePortalApi.virtualService.gateway` (515), `objectStore.route.gateway` (577) |
| `values/farmer.yaml` | `registry.idgenerator.idGenerator.istio.virtualservice.gateway` (63), `registry.staffUi…` (88), `registry.staffApi…` (117), `registry.partnerApi…` (140), `registry.beneApi…` (172) |
| `values/cropsown.yaml` | 55, 80, 158, 198, 241 (same five keys) |
| `values/livestock.yaml` | 55, 80, 156, 186, 228 |
| `values/da.yaml` | 55, 72, 102, 134, 215 |
| `values/farmer-connector.yaml` | `istio.virtualservice.gateway` (72) |
| `values/{farmer,cropsown,livestock}-dashboard.yaml` | `ingress.public.existingGateway` (25) |
| `values/oan-dashboards.yaml` | `ingress.private.gateway` (15) |
| `values/oan-messaging.yaml` | `ui.gateway` (16); add `api.gateway` |

Charts pass `gateway:` through without `tpl` (`chart:…commons-services…/values.yaml:1-3`), so it can't follow a global.
openg2p-test generated this overlay with `openg2p-test-env/values/tools/gateway-overlay.py`; reusable for ATI.

### 4.4 Other domain-bearing keys

`oanstaging.com` occurrences to replace: commons-base 7, commons-services 56, farmer 43, cropsown 44, livestock 43,
da 40, each dashboard 5, oan-dashboards 3, oan-messaging 5, farmer-connector 4, commons-partners 1. Kinds of keys:
`global.baseDomain`, `keycloakBaseUrl/IssuerUrl/ExternalIssuerUrl`, all `*_TOKEN_URL`, `KEYCLOAK_LOGOUT_URL`,
`iamUrl`/`IAM_URL`/`iamPublicUrl`, `COOKIE_DOMAIN`/`cookieDomain`/`authCookieDomain`/`staffPortalCookieDomain`
(`.qa.oanstaging.com` → `.<ati-domain>`), registry hostnames, `PARTNER_INGEST_URL`, `registrantAuth.*`, eSignet
`issuer/serverMetadataUrl/jwtAssertionAud`, the aggregation catalog `partner_api.base_url`s (`commons-services.yaml:310,365,437`),
`oan-dashboards` A2C URL (`oan-dashboards.yaml:10`), `CONNECTOR_CORS_ORIGINS` (`farmer-connector.yaml:36`).
The `commons-base` default `global.baseDomain` is `{{ .Release.Namespace }}.openg2p.org` (`values.yaml:7`): must be set.

### 4.5 How TLS ends on staging, and what ATI needs

Staging: one host nginx on the single box (`ingress/nginx.conf`), Let's Encrypt HTTP-01 certificate for the names in
`certificate-names.txt` (not a wildcard, `docs/release/environments.md:21-24`), plain HTTP to Istio on 8080 via an
upstream `istio_ingress` defined outside this file. Keycloak runs `proxy: edge` + `proxyHeaders: xforwarded`
(`chart:…commons-base…/values.yaml:795-806`).

Settings in staging's proxy that ATI's front proxy must reproduce (`ingress/nginx.conf`): `client_max_body_size 100m`
(23); `proxy_request_buffering off` (25, uploads to Garage/ODK/connector); 300 s send/read timeouts (26-28); larger
proxy buffers for OIDC cookies (30-33); `Host`, `X-Forwarded-Host`, `X-Forwarded-Proto https`, `X-Forwarded-For`,
WebSocket upgrade headers (36-42). ATI target: proxy → any worker `:30080`.

**In-cluster calls to public names.** Registries, Consent, Aggregation, IAM and ODK call `https://keycloak.<domain>`
(token URLs and issuers: ~170 env vars in the staging renders), `https://garage.<domain>` (S3), `https://esignet.<domain>` and
the partner API hosts. On staging these resolve to the same box. On ATI: CoreDNS must resolve `*.<ati-domain>` (public
DNS or a split-horizon override as openg2p-test did, test-runbook `:1132`), the proxy must accept connections from the
worker IPs, and the certificate must chain to a **public CA**: the images (Python, Java, Node) carry their own trust
stores and the charts have no hook to add a private CA.

---

## 5. Everything else that must change for ATI

### 5.1 Storage (all RWO; **no RWX needed** by any release here)

| PVC | Release | Size | Class today | ATI |
|---|---|---|---|---|
| `data-commons-garage-0`, `meta-commons-garage-0` | commons | 16Gi + 1Gi | default | `harvester`; size per §6 |
| `data-commons-kafka-controller-0` | commons | 8Gi (`chart:…kafka/values.yaml:870-873`) | default | `harvester` (or turn persistence off; Kafka retention is 2 h, `commons-base values.yaml:391-392`) |
| `commons-softhsm` | commons | 10M | default | `harvester`; eSignet/mock keys live here. **Back it up** |
| `commons-services-keymanager` | commons-services | 10M (`chart:…keymanager/values.yaml:257-263`) | default | `harvester`; holds `keystore.p12` |
| `commons-postgresql` (8Gi), `commons-minio` (16Gi) | commons | | | **not created** on ATI |
| Redis (`commons-redis*`, `*-registry-redis`) | | emptyDir (persistence off, `commons-base values.yaml:234-235,255-256`) | | unchanged |

RWX would only be needed by Frappe apps (grievance/A2C `sites` volume, `docs/external-db-and-nfs.md:38`), not in scope.
Harvester's handling of a **10M** claim (minimum/rounding) is not known; check the first bound size.

### 5.2 Scheduling and resources

- **No** nodeSelector, tolerations, node affinity, hostPath, hostNetwork or privileged container in any render. Pods
  spread freely over the 5 workers.
- Rendered requests (staging values, incl. staging's MinIO and bundled PG): **80 pods, ~3.9 vCPU, ~27 GiB requested,
  ~53 GiB of memory limits**. Far below 5 × 32 vCPU / 64 GB. Largest requests: eSignet 2Gi, Keycloak 1Gi, keymanager
  1Gi, Kafka controller 1.5Gi (limit 3Gi, staging overlay `commons-base.yaml:20-31`, keep it).
- **Celery**: see §2.5. On 32-vCPU nodes an uncapped worker forks 32 processes against a 2560Mi limit.
- **Node disk ~28.5 GB** holds images and emptyDirs. The renders pull ~90 distinct images (51 from Docker Hub, 3
  from ghcr.io, ~38 from ECR). Image sizes were not measured; with Commons' Java/ODK images concentrated on one node,
  image GC / DiskPressure is a real risk. Check `kubelet` image GC thresholds and watch `imagefs` after install.

### 5.3 ECR pull secrets

**Staging needs the EC2 node IAM role, no keys.** Every refresher runs `aws ecr get-login-password` with no credentials
(`addons/commons-ecr-pull-secret/templates/_helpers.tpl:28-30`; registries `chart:…/templates/_ecr.tpl:46-48`;
dashboards `values.yaml:30-39`; `docs/ecr-pull-access.md:8-9,82-83` confirm the token is the node role's). On ATI there
is no instance metadata, so these pre-install hooks fail and take the install with them. Also, the registry refresher
**replaces** the `default` ServiceAccount's `imagePullSecrets` with its own Secret (`_ecr.tpl:66-70`), which would
remove ATI's `ecr-creds`.

What each workload expects, and the ATI setting:

| ns | Workloads pulling from ECR | How they find a pull secret | ATI setting |
|---|---|---|---|
| commons | Consent API/partner API/UI/sanity/expire CronJob, Master Data geo-seed | `default` SA (no list) | add `commons` to the `ecr-creds` CronJob and patch `commons/default` |
| commons | aggregation-api, consent partner portal | explicit `ecr-pull-secret` (`chart values.yaml:1037-1038,1267-1268`) | set both lists to `ecr-creds`, or have the CronJob also write `ecr-pull-secret` in commons |
| commons | oan-messaging (12 workloads, own SAs) | explicit `ecr-pull-secret` (`addons/oan-messaging/values.yaml:9-10,65-66`) | same |
| commons | oan-dashboards (SA `oan-dashboards`) | own refresher `oan-dashboards-ecr` | `ecrPullSecret.enabled: false`, `imagePullSecrets: [{name: ecr-creds}]` |
| farmer/crop/live/da-registry | all registry pods + hooks | `default` SA | `ecrPullSecret.enabled: false` in all 4 values (`farmer.yaml:202-206`, `cropsown.yaml:289-296`, `livestock.yaml:276-280`, `da.yaml:224-232`); ATI's patch does the rest |
| farmer | connector (SA `farmer-registry-connector-sa`) | explicit `farmer-registry-ecr-pull-secret`, `ecr-pull-secret` (`farmer-connector.yaml:29-31`) | `imagePullSecrets: [{name: ecr-creds}]` |
| farmer/crop/live | registry dashboards (own SA) | own refresher `<release>-ecr` | `ecrPullSecret.enabled: false` + `imagePullSecrets: [{name: ecr-creds}]` |

Do not install `commons-ecr-pull-secret` on ATI. Also confirm `OAN_ECR_READ` can read the **`eoan/*`, `openg2p/*` and
`oan/*`** repository prefixes all used here (`docs/ecr-pull-access.md:69-91`).

### 5.4 Keycloak realms, clients, users

| Item | Created by | ATI note |
|---|---|---|
| Realms `master`, `staff` | commons-base keycloak-init | automatic |
| Realm **`partner`** + client `consent-partner-portal`, roles, `partner_id` claim | **by hand** (no chart creates it; used by Consent and Aggregation, `chart values.yaml:797-798,1249-1250,1273-1276`; `docs/consent-aggregation-prerequisites.md:50-51`) | manual, or disable the portal |
| Staff clients `openg2p-kafka`, `openg2p-minio` | commons-base | `openg2p-minio` is unused on ATI |
| `openg2p-odk`, `staff-portal`, `registry-connector`, `registry-connector-ui` (redirects `connector-*.<baseDomain>`), `da-services-backend`, `aggregation-layer-staff`, `master-data`, `awe-admin-portal`, `awe-admin-resolver`, `consent-manager`, `consent-manager-ui`, `iam-staff-ui`, `commons-services-staff-portal` | commons-services | redirect URIs are applied only at creation (`docs/staging-urls.md:56-58`); `keycloakPublicClientUrls.prune: true` reconciles three (`commons-services.yaml:539-559`) |
| `<release>-staff-portal` per registry; sample users **`alex.carter`, `nina.patel`** (password `global.aweApproverUserPassword`, default `pass`, `chart:…openg2p-registry/values.yaml:231`) | registry charts | demo approvers with a known password: decide |
| Staff `admin` user, password `admin` | commons-base keycloak-init (`values.yaml:105-119`) | replace before the login page is public (openg2p-test did, test-runbook `:1139`) |
| `oan-messaging-ui`, dashboard clients + tile grants | their releases (`grantUsers`) | users must already exist |
| eSignet client `oan-iam-bene` (login provider id 11) | `iamBenePortalApi` (`commons-services.yaml:510-532`) | hosts change |

### 5.5 Partners and signing keys

| What | Where | ATI |
|---|---|---|
| `PARTNER_STAFF_PORTAL` + public key | `values/commons-partners.yaml:5-22`, token URL `:25` | copy (private half was discarded), change token URL |
| `Crop_sown_partner_internal`, `Live_stock_partner_internal`: Ed25519 lookup keys in Secrets `crop-farmer-lookup-signing-ed25519`, `livestock-farmer-lookup-signing-ed25519` (key file `private-key.pem`), kids in `cropsown.yaml:137`, `livestock.yaml:135` | hand-provisioned + registered in PM | new keys + PM registration |
| Farmer DCI response key (kid `farmer-registry-dci-rsa`), its **public key pinned** in `cropsown.yaml:273-284`, `livestock.yaml:257-268` | staging's own key; `dciSigning.enabled` is false in the chart (`values.yaml:456-457`) and in staging values, so how staging's Farmer gets it is **not visible** here | new key on ATI and update both pins |
| `farmer-partner` (connector) | connector `partnerRegistration` hook (`farmer-connector.yaml:73-78`) | automatic |
| Aggregation signing `aggregation-api-signing-rsa-20261023` (`password`, `aggregation.p12`), registered as `PARTNER_AGGREGATION_LAYER` | by hand (`docs/consent-aggregation-prerequisites.md:47`) | new |
| PM partner count differs dev 20 vs staging 8 (`docs/release/environments.md:277`) | | ATI starts empty |

### 5.6 Secrets that must exist before install (made by hand on staging; names only)

| ns | Secret (keys) | Needed by | Source on ATI |
|---|---|---|---|
| commons | `commons-postgresql` (`postgres-password`) | every Commons DB Job, keymanager | superuser of the chosen PG |
| commons | `commons-websub-encryption` (`encryption-key`, 16 chars, never rotate) | WebSub (`chart values.yaml:12`) | generate |
| commons | `aggregation-api-runtime`, `aggregation-api-signing-rsa-20261023` (`password`, `aggregation.p12`) | aggregation API (required) | generate, or disable aggregation |
| commons | `consent-manager-otp-dev` (`minio-access-key`, `minio-secret-key`, `otp-salt`; optional `oan-phone-map`) | Consent API, partner API, expire CronJob (non-optional keys) | create (keys per §6 item 9) |
| commons | optional: `consent-sms8028`, `oan-caller-dpi-consent`, `agent-portal`, `*-awe-callback-hmac` | | only if used |
| farmer, crop, live, da-registry | `commons-postgresql` (`postgres-password`) | postgres-init, idgen pg-init, farmer registrant-auth, connector | copy |
| farmer, crop, live, da-registry | `commons-keycloak` (`admin-password`) | registry keycloak-init, sample-approver-password; dashboard iam-setup | copy |
| farmer, crop, live, da-registry | `awe-db-user` (`awe-db-user-password`) | db-seed (writes AWE policies) | copy |
| farmer, crop, live | `master-data-db-user` (`master-data-db-user-password`) | db-seed | copy |
| live, da-registry | `master-data` (`master-data-db-user`) | DA celery + db-seed, livestock reporting (`chart:openg2p-da-registry…/values.yaml:14-15`) | copy (same password, other name/key) |
| farmer, crop, live, da-registry | `commons-services-staff-portal` (`client_secret`) | Master Data/PM calls (marked optional, but writes fail without it: `FARMER-INSTALL-FROM-RANCHER.md:62`); connector `partner-key` hook (required) | copy |
| farmer, crop, live, da-registry | `commons-minio` (4 keys) | registries | **credentials sync** (not by hand) |
| crop / live | `crop-farmer-lookup-signing-ed25519` / `livestock-farmer-lookup-signing-ed25519` | all four registry pods (volume, required) | generate |
| da-registry | `da-keycloak-users` (`initial-password`) | DA celery (`da.yaml:200-203`) | create |
| farmer | `oan-registry-intake-key` (optional; generated if absent) | registrant-auth | — |

Created automatically (no action): DB user Secrets (pre-install hooks with `lookup`), `commons-keycloak`,
`commons-minio`, Keycloak client Secrets, `iam-bene-esignet-key`, oan-messaging's Secrets, connector credentials.
Secret copies go stale when the source changes; nothing on staging syncs them except `commons-minio` and the rotation Job.

### 5.7 ExternalName aliases

| Alias | ns | Why |
|---|---|---|
| `commons-postgresql` → `registry-db.db-proxy.svc.cluster.local` | commons | §2.2 |
| `commons-services-awe` → `commons-services-awe.commons.svc.cluster.local` | farmer, crop, live | db-seed waits for `http://commons-services-awe:80/v1/awe/health` (hard-coded short name). DA gets it from `commonsServiceAliases` (`da.yaml:236-238`); the others are hand-made on staging |
| `commons-services-websub` | farmer | Farmer leaves `global.websubBaseUrl` at the short default `http://commons-services-websub` (`chart:…openg2p-registry/values.yaml:104`); simpler: set it to the FQDN as `cropsown.yaml:4`/`livestock.yaml:4` do |

### 5.8 SMTP, SMS, notifications

| Item | Staging | ATI |
|---|---|---|
| Mail (`mail.enabled`) | false (`commons-base values.yaml:212-214`) | same unless SMTP is provided |
| Novu | disabled | same |
| Registry notifications | `notificationEnabled: false`, `NOTIFICATION_ENABLED: 'false'` everywhere | same |
| Consent SMS via 8028 | `CONSENT_MANAGER_SMS8028_ENABLED: 'false'` (`commons-services.yaml:266`); chart URL `https://8028.et:3400/sms-api/v1` | 8028 is an Ethiopian gateway: possibly reachable from ATI; decision |
| oan-messaging | `fake8028.enabled: true` (fake gateway), smoke sender on | decide real 8028 (Secrets `oan-messaging-sms8028*`) vs fake |
| Jenkins failure mail | hard-coded recipients (`staging-commons.Jenkinsfile:143`) | n/a |

### 5.9 Hard-coded to staging / AWS / Jenkins

| What | Where | ATI |
|---|---|---|
| `qa.oanstaging.com`, cookie domain `.qa.oanstaging.com` | all values, `endpoints.yaml`, `ingress/*` | `<ati-domain>` |
| `istio-system/staging` | §4.3 | ATI gateway |
| ECR `379220350808.dkr.ecr.ap-south-1.amazonaws.com` + node IAM role | images (all files), ECR refreshers | keep registry; credentials via `ecr-creds` |
| AWS S3 bucket `a2c-webhook` (ap-south-1) for Consent OTP | `commons-services.yaml:258-262` | §6 item 9 |
| A2C at `https://a2c-develop-gateway.oanstaging.com` | `oan-dashboards.yaml:10` | ATI A2C or empty (hides it) |
| Box address `server: 52.66.116.220`, deployer kubeconfig server `https://10.0.1.212:6443` | `endpoints.yaml:7`, `rbac/commons-deployer-rbac.yaml:28` | n/a |
| Jenkins credentials `staging-commons-deployer-kubeconfig`, `staging-commons-secret-values`, agent `oan-ci-deploy`; registry deployer SA `live/livestock-ci` | Jenkinsfile, `rbac/*` | manual helm unless ATI gets a CI path |
| Delivery records (ConfigMaps `*-delivery`) | deliver scripts | fine to keep using the scripts by hand |
| NFS | none in staging values (dev only: `environments/dev/values/nfs-csi.yaml`) | none |
| Names containing `staging` | `farmer-connector-v2-staging-db/-signing`, keyId `farmer-connector-v2-staging` (`farmer-connector.yaml:9-10,23`, `farmer-connector-credentials.yaml:2-4`) | rename to `ati` (cosmetic) |
| Hand-applied cluster state outside Helm on staging | aliases, Secret copies, old ECR secrets (`cropsown-ecr`, `ecr-pull-secret` names kept for pods patched by hand, `cropsown.yaml:291-293`, `da.yaml:226-229`) | don't copy those name workarounds |

### 5.10 Outbound internet the cluster needs

Docker Hub (~51 images incl. `bitnami/kubectl:latest`, `jbergknoff/postgresql-client:latest`), ghcr.io (ODK/Enketo/pyxform),
ECR, **github.com** at pod start (keymanager, eSignet and mock identity clone `openg2p/mosip-config` and
`mosip/keymanager|esignet|esignet-mock-services` for config and DB scripts; `springConfig.gitRepo`,
`chart values.yaml:262-266,460-463,500-503`), Alpine package mirror (`apk add` in two sync Jobs),
`raw.githubusercontent.com` for the Rancher repo, OpenStreetMap/open-meteo from browsers (CSP).

### 5.11 Chart behaviours to set explicitly

| Behaviour | Fix |
|---|---|
| 3 ServiceMonitors (no CRD on ATI) | `esignet.metrics.serviceMonitor.enabled`, `keymanager.metrics.serviceMonitor.enabled`, `mock-identity-system.metrics.serviceMonitor.enabled` = false (`chart:…esignet/values.yaml:323-339`, `…keymanager/values.yaml:290-306`, `…mock-identity-system/values.yaml:321-337`) |
| `aggregationApi` block is dead in dev.58 (no template reads it; the comment at `commons-services.yaml:490-491` is stale) | drop it |
| Enketo/keymanager secrets | generated on first install (`common.secrets.passwords.manage`: `…odk-central-enketo/templates/secret.yaml:11-13`, `…keymanager/templates/secret.yaml:12`); capture them into an ATI secret-values file afterwards, as staging did. `enketo-api-key` takes its provided value from `enketoLessSecret` (`secret.yaml:13`, upstream bug) |
| geo seed | `master-data.geoSeed.load.geo: true` for the first install only (`commons-services.yaml:48-53`, `docs/staging-urls.md:119`); `samples: true` is a staging choice |
| SoftHSM race | on first install eSignet and mock identity crash-looped on SoftHSM keys written before their schema existed (test-runbook `:1144-1159`). Let the schema Jobs finish first; never two SoftHSM writers |
| Grants for users that don't exist yet | `aggregationStaffGrant.users` (`commons-services.yaml:498-499`), dashboards/oan-messaging `grantUsers`: hooks exit with an error |
| `keycloak-init` doesn't update existing clients | redirect changes need Keycloak edits or the prune Job (`docs/commons-upgrades.md:138-145`) |
| Rancher upgrade timeout | 900 s (`docs/commons-upgrades.md:118-119`) |

---

## 6. Open decisions for you

1. **ATI base domain** (e.g. `oan.<something>.gov.et`): replaces ~260 `oanstaging.com` references, the cookie domain, the Gateway host and the certificate.
2. **TLS**: who terminates it (ATI proxy vs Istio on 30443), which certificate (must chain to a public CA, §4.5), and whether pods resolve the public names via public DNS or a CoreDNS split-horizon.
3. **Where Commons DBs live** and **which superuser Kubernetes gets**. Commons needs 13 DBs / 14 roles / ~35 idle connections;
   registries need direct SQL to `master_data`, `awe`, `mosip_esignet` on the same host (§2.3). Same server = no patches.
   Also: give Kubernetes the VM's `postgres` password, or a separate superuser role for provisioning.
4. **Superuser rotation**: skip the Kubernetes rotation chart (recommended) or adopt it with the VM's file in mind.
5. **Garage**: data PVC size (16Gi default), `harvester`, and the layout capacity to set after install.
6. **Other stateful pieces on `harvester`**: Kafka controller 8Gi (or persistence off), SoftHSM and keymanager 10M (back them up).
7. **ECR**: extend `ecr-creds` to `commons` (and decide: write it also as `ecr-pull-secret`, or override every list to `ecr-creds`).
8. **Which Commons features to run**: ODK Central, Aggregation API + Consent partner portal (need the `partner` realm and hand Secrets), eSignet mock + mock identities, IAM beneficiary portal, oan-messaging (fake 8028 or real).
9. **Consent OTP copy**: AWS S3 as staging, a Garage bucket + key, or `CONSENT_MANAGER_OTP_PUBLISH_ENABLED: 'false'` (the documented decision on dev: keep OTP off until SMS).
10. **Sample data/users**: Master Data sample people (staging on), demo approvers `alex.carter`/`nina.patel` with password `pass`, staff `admin/admin`.
11. **Celery concurrency** per registry worker on 32-vCPU nodes.
12. **Which hosts are public** vs internal only (Keycloak admin/master realm, kafka UI, AWE, IAM staff UI, Master Data UI, idgenerator hosts).
13. **How releases are delivered** to ATI: manual helm from a master, Rancher UI, or a CI agent that can reach ATI.
14. **A2C URL** for oan-dashboards.

---

## 7. Proposed `environments/ati/` layout

| Staging file | ATI action | What changes |
|---|---|---|
| `commons-base.chart` | **copy** | — |
| `commons-services.chart` | **copy** | — |
| `commons-services.retired-keys` | copy (harmless; unused on a first install) | — |
| `ingress/gateway.yaml` | **adapt** | name, `*.<ati-domain>`; drop the `*.oanstaging.com` line |
| `ingress/nginx.conf`, `ingress/certificate-names.txt` | staging-only | keep the proxy settings of §4.5 as a requirement for ATI's proxy; generate ATI's name list from rendered hosts |
| `endpoints.yaml` | **adapt** | `server`, `publicHosts`, re-read `verifiedRoutes` after install |
| `rancher/oan-staging-clusterrepo.yaml` | copy (if Rancher can reach GitHub) | — |
| `rbac/object-store-credentials-rbac.yaml` | **copy as-is** | — |
| `rbac/commons-postgres-superuser-copies-rbac.yaml` | only if decision 4 = adopt | — |
| `rbac/commons-deployer-*.yaml`, `registry-deployer-rbac.yaml`, `connector-definitions-rbac.yaml` | only with a non-admin CI deployer | kubeconfig server address; SA names |
| `values/commons-base.yaml` | **rewrite for a fresh install** | `global.baseDomain`, `kafkaUiHostname`, `garageHostname`; `postgresql.enabled: false`; `minio.enabled: false` (drop block); `kafkaUi…gateway`; `garage.persistence.*` (+ storageClass); keep `kafka.controller` heap/limits, `novu.enabled: false`; add `keycloak-init.staffAdminEmail`, `global.sysAdminEmail` |
| `values/commons-services.yaml` | **adapt** | 56 host refs, 28 gateway keys; `objectStore` (route host/gateway, `compatService.enabled: true`); `odk-central.s3ServerUrl`; `minioApplicationUrl: ''`; 3 × `metrics.serviceMonitor.enabled: false`; `geoSeed.load.geo: true` (first install), `samples`; Consent OTP block; aggregation catalog partner URLs; `iamBenePortalApi` hosts; `aggregationStaffGrant.users: []` at first; drop `aggregationApi`; `aggregation-api.imagePullSecrets`, `consentPartnerPortal.imagePullSecrets` if not using the `ecr-pull-secret` name |
| *new* `ati-secret-values` (outside git) | create after first install | `keymanager.p12KeystorePass`, `odk-central.odk-central-enketo.{enketoSecret,enketoLessSecret}` |
| `values/commons-ecr-pull-secret.yaml` | staging-only | replaced by `infra/ecr-creds-refresh` |
| `values/commons-postgres-superuser-rotation.yaml` | staging-only (or adapt `postgres.host`, empty `rotation.id`) | — |
| `values/commons-partners.yaml` | copy, **adapt** `partnerManager.tokenUrl` | — |
| `values/oan-dashboards.yaml` | **adapt** | host, gateway, A2C URL, `ecrPullSecret.enabled: false`, `imagePullSecrets` |
| `values/oan-messaging.yaml` | **adapt** | `cookieDomain`, `ui.host/iamUrl/staffPortalUrl/gateway`, add `api.gateway`, `imagePullSecrets` (both levels), `grantUsers`, `fake8028` |
| `values/farmer.yaml`, `cropsown.yaml`, `livestock.yaml`, `da.yaml` | **adapt** | ~40 host refs and 5 gateway keys each; `ecrPullSecret.enabled: false` (drop `name`/`registry`); farmer `global.websubBaseUrl` FQDN; crop/live `farmerReference.sourcePublicKey` + lookup kids; DB host keys only if not using the alias; Celery args |
| `values/*-dashboard.yaml` (3) | **adapt** | host, IAM URL, cookie domain, links, `existingGateway`, `ecrPullSecret.enabled: false`, `imagePullSecrets` |
| `values/farmer-connector.yaml`, `farmer-connector-credentials.yaml` | **adapt** | hosts, issuer, CORS, gateway, `imagePullSecrets`, token URL; optionally `staging` → `ati` in Secret names/keyId |
| *new* `k8s/` (outside Helm) | create | ExternalName aliases (§5.7), hand Secrets (§5.6), CoreDNS split-horizon if chosen, `ecr-creds` CronJob extended to `commons` |
