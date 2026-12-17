# ATI on-prem environment (`oan-cluster`)

OAN's registries and Commons on ATI's own infrastructure: a Rancher-managed RKE2 cluster on Harvester, with PostgreSQL
and object storage on separate VMs. Built to match `environments/staging` (same charts, same pinned versions) with the
ATI-specific differences kept here.

**Rules for this environment**

- Everything in Kubernetes is a **plain Helm release with a pinned chart version** (`helm upgrade --install`), visible in
  Rancher → Installed Apps. No controller (RKE2 `HelmChart`, Fleet, Argo) owns a release, so nothing changes unless
  someone runs the install again with a new version or values.
- **No secret in git.** Secrets are created on the cluster or the VMs from files kept outside git, and are never printed.
- VM packages are pinned (`apt-mark hold`), so unattended upgrades can't restart a database or object store.
- VM hostnames are set with `hosts/set-hostname.sh`, which stops cloud-init from resetting them at boot.

## Status (2026-12-04)

| Component | State | Where |
|---|---|---|
| PostgreSQL 16 for the registries: primary + streaming replica (VMs .204 / .203), PgBouncer, role check; for Commons: commons-db (.206), single server | **done** | [DB-SETUP.md](DB-SETUP.md), [hosts/pg/](hosts/pg/) |
| Database path in the cluster: `infra` Services → VMs, HAProxy `db-proxy` (5432 RW / 5433 RO) | **done** | Helm release `ati-platform`: [charts/ati-platform](charts/ati-platform/) + [values/ati-platform.yaml](values/ati-platform.yaml) |
| **Every** connection through HAProxy → **PgBouncer on each PostgreSQL VM** (.204, .203, .206; .205 too) → PostgreSQL; direct 5432 closed | **installed 2026-12-02** (ati-platform 0.6.1 rev 5 + [hosts/pg/pgbouncer/](hosts/pg/pgbouncer/)) | [PGBOUNCER.md](PGBOUNCER.md) |
| Private ECR pulls: CronJob refreshes `ecr-creds` in farmer, crop, live, da-registry, commons | **done** | [ECR-PULL.md](ECR-PULL.md), release `ati-platform` |
| Istio 1.31.4, ingress gateway only, **ClusterIP** behind ATI's Traefik (router for the charts' routes; no service mesh) | **done**; Traefik Ingress + Gateway installed; certificate Secret `istio-system/oan-tls` holds ATI's `*.ati.gov.et` certificate (2026-12-02), which covers the OAN names `<name>-oan.ati.gov.et` (next row) | [ISTIO.md](ISTIO.md), [install/istio.sh](install/istio.sh), [install/tls-secret.sh](install/tls-secret.sh), [values/istio/](values/istio/) |
| Garage object store on 4 VMs (.199–.202), replacing MinIO | **done** except the public S3 route (needs the domain): 4-node cluster, 3 copies, **1.9 TB usable**, 9 buckets + 2 keys; S3 for pods via `commons-garage:3900` / `commons-minio:9000`; Secret `commons/commons-minio` | [GARAGE.md](GARAGE.md) |
| Garage UI (Noooste/garage-ui v0.14.0, read-only, Keycloak staff login, group `garage-ui-viewers`) at `garage-ui-oan.ati.gov.et`: own chart and release `garage-ui` (after the platform and Commons) | **installed 2026-12-08**: release `garage-ui` rev 1 (first inside ati-platform 0.9.0, moved the same day; ati-platform 0.10.0 rev 17 keeps `garage-admin`); token Secret made by hand in Rancher, scope checked; open: DNS for `garage-ui-oan`, first users in `garage-ui-viewers` | [GARAGE-UI.md](GARAGE-UI.md) |
| Web addresses **`<name>-oan.ati.gov.et`** (decided 2026-12-04, so ATI's `*.ati.gov.et` certificate covers them): `values/domain.yaml` + generated `values/hosts/`, checked by the install scripts; Keycloak route in ati-platform 0.8.0 | **switched 2026-12-04/05**: ati-platform, Commons and all four registries serve only the `-oan` names (certificate verifies); ATI's 32 DNS records exist (2026-12-05); Commons and farmer re-run, both `deployed` (revision 4); crop, livestock and DA: re-run pending (HOSTS.md) | [HOSTS.md](HOSTS.md) |
| Commons (`openg2p-commons-base` 2.3.4 + `commons-services` 1.0.0-dev.58), core + ODK | **installed 2026-12-01**: all workloads ready, geography loaded; IAM registrations done 2026-12-05 (`commons-services` revision 4, `deployed`) | [COMMONS.md](COMMONS.md) |
| Rancher: repository `ati-helm` (ati-platform chart), what Rancher upgrades can and cannot do | `ati-platform` **0.8.0 deployed** (revision 11, 2026-12-04; `ingress.routes`: the `keycloak-oan` route, HOSTS.md). In Rancher's Edit YAML only add or change lines: a deleted line is sent as `null` and removes the chart's default | [RANCHER.md](RANCHER.md) |
| Database router `db-proxy/db-router` (PgBouncer, session mode): one name for the registry and Commons servers, chosen by database name; every setting in `values/ati-platform.yaml` (`dbRouter`), its sign-in role made by the chart | **installed 2026-12-02** (ati-platform 0.6.1; behind it HAProxy + the VMs' PgBouncer); checked with Commons' users | [FARMER.md](FARMER.md#database) |
| PostgreSQL 16.15 + PgBouncer on **service-db** (.205), single read-write server, from `hosts/pg/apply.sh` (servers, install.sh) | **installed 2026-12-03** (599.7 GB volume; 6432/8008 from the workers only). For namespace **a2c** (A2C) and later services; cluster name **`service-db.db-proxy`** (5432 RW / 5433 RO), installed with ati-platform 0.7.0 | [DB-SETUP.md](DB-SETUP.md) |
| Farmer registry (`openg2p-farmer-registry` 1.0.2-staging.5) | **installed 2026-12-03**, `-oan` names since revision 3 (2026-12-04); revision 4 (2026-12-05, after ATI's DNS) `deployed`: databases, Keycloak client, all 7 workloads, IAM registration, db-seed, sanity and reporting views. Worker disks rebalanced (.108 92 % -> 51 %) but 30 GB is too small long term (sizing: 200 GB) | [FARMER.md](FARMER.md); background: [STAGING-TO-ATI-CONFIG.md](STAGING-TO-ATI-CONFIG.md) |
| Crop (`openg2p-cropsown-registry` 1.0.0-staging.60, ns `crop`), livestock (`openg2p-livestock-registry` 1.0.0-rc.484, ns `live`), DA (`openg2p-da-registry` 1.0.1-staging.1, ns `da-registry`) | **installed 2026-12-04**, `-oan` names since 2026-12-05 (crop and livestock revision 2, DA revision 3); all workloads up, Helm status failed at the IAM registration hook (their 07:36 UTC run came before ATI's DNS); db-seed and sanity run on a re-run (re-run `install/crop.sh`, `install/livestock.sh`, `install/da.sh`; HOSTS.md) | [HOSTS.md](HOSTS.md) |
| Farmer app backend (mobile BFF `oan_farmer_app_service`: `oan-farmer-app-service` 0.0.1-staging.6 + APISIX routes `oan-farmer-app-gateway` 0.0.1-develop.10, ns `farmer-app`) | **installed 2026-12-08** (API and desk answer through the ingress). Open: DNS for `farmer-app-service-oan` + `farmer-app-service-desk-oan`; farmer login needs a decision (the chart offers only eSignet, which is off on ATI); grievance calls answer 503 until `grievance-service-oan` has DNS; APISIX rate limits see a node's address, not the client's (FARMER-APP.md, Notes) | [FARMER-APP.md](FARMER-APP.md) |
| DA services + DA app UI (`oan-da-services` / `oan-da-services-gateway` 0.0.11-staging.19, `oan-da-app-ui` 0.0.1-staging.11, ns `da-app`; not the DA registry) | **configured 2026-12-07**: `install/da-app.sh` after ati-platform (ECR + routes); DNS for `da-app-oan`, `da-services-oan`, `da-services-desk-oan` | [DA-APP.md](DA-APP.md) |
| Land API (NRLAIS land lookups, `oan-land-api-integration` 0.1.0-develop.3, ns `farmer-services`, like dev/QA) at `nrlais-oan.ati.gov.et/v1/lookups` only: own chart and release (`land-api` chart, release `oan-land-api-integration`), database on service-db, setup Job for the logins, Keycloak client and partner | **installed 2026-12-16** (release revision 2, `land-api` 0.1.2; ati-platform revision 18 adds `farmer-services` to the ECR refresh): setup Job done (service-db database, registry login, Keycloak client, partner), pods running. Open: the NRLAIS address and key (lookups fail until then), DNS for `nrlais-oan` | [LAND-API.md](LAND-API.md) |
| NIDP integration (Fayda checks, `oan-nidp-integration` 0.1.0-develop.1, ns `farmer-services`, like dev/QA; no public route): own chart and release (`nidp` chart, release `oan-nidp-integration`), database on service-db, setup Job; Gen 2 retries off | **installed 2026-12-17** (release revision 1, `nidp` 0.1.0): setup Job done (service-db database and login), pod running, `/health` and both `/status` pages answer, all workers disabled. Retries need NIDP's address from ATI and `gen2.accounts` | [NIDP.md](NIDP.md) |
| Pula integration (`oan-pula-integration` 0.1.0, chart copied from the pula repo's staging branch, ns `farmer-services`) | **prepared**: `install/pula.sh` after ati-platform (ECR for `farmer-services`) and `install/pula-secrets.sh`; registry accounts (Keycloak `pula-writer`, partner `pula-partner`, `pula_reader`) after | [PULA.md](PULA.md) |

**`ati-platform`** (release in `infra`, `install/ati-platform.sh`) holds everything the environment adds to the cluster
besides Istio: Services for the VMs, the HAProxy proxy (PostgreSQL + Garage S3), the Commons names `commons-postgresql`
/ `commons-garage` / `commons-minio`, the ECR refresher, and (0.3.0, prepared) the web entry (Istio Gateway + Traefik
Ingress `istio-system/oan`) and the credentials-sync Roles. It adopted the objects first applied with `kubectl`
(`--take-ownership`, 2026-11-30). Every object is `helm.sh/resource-policy: keep`, so an uninstall can't cut the
database or object store. Secrets stay outside Helm: `infra/ecr-refresh-aws` (ECR-PULL.md), `commons/commons-minio`
(GARAGE.md), the Commons Secrets of `install/commons-secrets.sh` (COMMONS.md) and the web certificate
`istio-system/oan-tls` of `install/tls-secret.sh` (ISTIO.md).
The Garage UI is a separate release, **`garage-ui`** (`install/garage-ui.sh`, after the platform and Commons;
[GARAGE-UI.md](GARAGE-UI.md)); ati-platform gives it the Service `infra/garage-admin` in front of the Garage VMs.
The land API is one too, **`oan-land-api-integration`** in `farmer-services` (chart `land-api`, `install/land-api.sh`;
[LAND-API.md](LAND-API.md)): the service's own chart unchanged inside, plus its Secret, setup Job and route.
So is the NIDP integration, **`oan-nidp-integration`** in `farmer-services` (chart `nidp`, `install/nidp.sh`;
[NIDP.md](NIDP.md)): the service's oan-helm chart unchanged inside, plus its Secret and setup Job.

## Address map (10.1.165.0/24)

| Address | Host | Role |
|---|---|---|
| .114, .120, .122 | oan-cluster-master-pj6xc-* | RKE2 control plane + etcd (8 vCPU / 12 GB, 57 GiB disk). `kubectl`/`helm` run on .114. Since 2026-12-07 (Rancher replaced every machine; before: .107, .112, .113) |
| .117, .118, .121, .123, .124 | oan-cluster-worker-t4rlh-* | RKE2 workers (32 vCPU / 64 GB, 222 GiB disk each) since 2026-12-07 (before: .105, .108–.111 with ~28.5 GB disks). The DB and Garage VMs let in the subnet 10.1.165.0/24, so new worker addresses need nothing: [DB-SETUP.md](DB-SETUP.md), "Worker addresses" |
| .204 | registry-db-pri | PostgreSQL 16 primary, PgBouncer :6432, role check :8008 |
| .203 | registry-db-rep | PostgreSQL 16 hot standby, PgBouncer :6432, role check :8008 |
| .206 | oan-common-db-01 (commons-db) | PostgreSQL 16 for Commons, single read-write server, PgBouncer :6432, role check :8008 |
| .205 | oan-service-db-01 (service-db) | PostgreSQL 16 (its apps not decided yet), single read-write server, PgBouncer :6432, role check :8008 ([DB-SETUP.md](DB-SETUP.md), "service-db") |
| .199, .200, .201, .202 | garage-1 … garage-4 | Garage object store cluster (4 vCPU / 16 GB, 60 GiB meta + 1.41 TiB data each), see [GARAGE.md](GARAGE.md) |
| .208 | oan-sandbox-01 | admin / jump host on the same network |

## Cluster facts

| | |
|---|---|
| Kubernetes | RKE2 v1.35.10 (Rancher-provisioned on Harvester), Calico, containerd 2.2 |
| Storage | StorageClass `harvester` only (default) |
| Ingress | Front door: RKE2's **Traefik** (IngressClass `traefik`, LoadBalancer 10.1.165.53), which ends HTTPS and forwards to the Istio gateway (ClusterIP), which routes by the charts' VirtualServices. Traefik's CRDs include the Kubernetes Gateway API, so use `gateways.networking.istio.io` with kubectl |
| Not installed | cert-manager, Prometheus operator |
| App namespaces | commons, farmer, crop, live, da-registry, a2c, grievance, farmer-app, da-app, farmer-services (created by ATI in Rancher, each in its own Rancher project); infra, db-proxy, istio-system (this environment) |
