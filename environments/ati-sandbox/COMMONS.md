# Commons on oan-cluster (installed 2026-12-01; IAM registrations done 2026-12-05, after ATI's DNS)

OpenG2P Commons for ATI: release **`commons`** (`openg2p-commons-base` 2.3.4) and release **`commons-services`**
(`openg2p-commons-services` 1.0.0-dev.58), namespace `commons`, both plain pinned Helm releases from this repository.
Adapted from `environments/staging`; every ATI difference is in the files below.

## Install result (2026-12-01)

| Step | Result |
|---|---|
| ati-platform revision 3 | Gateway + Ingress `istio-system/oan`, 4 Roles/RoleBindings. `*.oan.ati.gov.et` through Traefik 10.1.165.53 reaches Istio (`server: istio-envoy`, 404 until a route exists), HTTP and HTTPS; other hosts stop at Traefik |
| Secrets | `commons-postgresql` (32-char password from commons-db), `commons-websub-encryption`, `consent-manager-otp-dev`; a pod logged in to commons-db as `postgres` through `commons-postgresql` |
| `commons` revision 1 | **deployed**. Keycloak (realms `master`, `staff`, issuer `https://keycloak.oan.ati.gov.et/realms/staff`), Kafka + UI, Redis ×2; databases `keycloak`, `odkdb`, `mosip_keymgr`; all 5 jobs complete |
| `commons-services` revision 1 | **failed** (Helm status), but **all 28 workloads ready**, 17 routes, databases `master_data`, `awe`, `iam`, `audit_manager`, `partner_management`, `consent_manager`. Hooks done: db-password-sync, Consent sanity (6 passed), **Master Data geography + code lists** (14 / 125 / 1,362 / 19,535 units, published), Garage credentials copied to farmer/crop/live/da-registry |
| Failed | IAM registration of Master Data (regular Job) and AWE (hook): the IAM staff API calls Keycloak's admin API at `https://keycloak.oan.ati.gov.et` (`IAM_STAFF_KEYCLOAK_ADMIN_URL` / `_BASE_URL`, derived from the domain), which has no DNS yet (`Name does not resolve`) |
| Not run (after the failed hook) | partner-management IAM registration, Keycloak public-client URLs, ConfigMap pod roll-out, hook stamps |
| Nodes | workers' 28.5 GB disks 36–56 % used (images 5.7–9.9 GB) with Commons only; kubelet starts deleting images at 85 % |

The nodes resolve through ATI's internal DNS (10.1.10.30/.35/.40, which already answers `rancher.ati.gov.et` with an
internal address), so once ATI adds the OAN names → 10.1.165.53 there, pods resolve them with no cluster change.
**Since 2026-12-04 the names are `<name>-oan.ati.gov.et`** (covered by ATI's installed `*.ati.gov.et` certificate):
[HOSTS.md](HOSTS.md) has the names, the files and the steps to switch the cluster.

**To finish** (after the switch to the `-oan` names and ATI's DNS records, HOSTS.md): run `install/commons.sh services` again (nothing to delete: the IAM registration Job's name carries the release
revision, so each upgrade makes a new one; checked 2026-12-04, `...-register-3`). The upgrade re-runs every after-install job.
`master-data.geoSeed.load.geo` is already `false` for that run.

| File | What |
|---|---|
| [`commons-base.chart`](commons-base.chart) | `2.3.4 <sha256>`: downloaded from OpenG2P's Helm repo by the install script, checked against the sha256 (same pin as staging) |
| [`commons-services.chart`](commons-services.chart) | `1.0.0-dev.58`: archive `repository/openg2p-commons-services-1.0.0-dev.58.tgz` in this repo, checked against `repository/SHA256SUMS` (same pin as staging) |
| [`values/domain.yaml`](values/domain.yaml) | **the only place the domain is set** (`global.baseDomain: ati.gov.et`, `global.hostSuffix: "-oan"`). Every install script passes it first to every release, then `values/hosts/<release>.yaml` (each web address as `<name>-oan.<domain>`, generated: [HOSTS.md](HOSTS.md)); nothing else names the domain |
| [`values/commons-base.yaml`](values/commons-base.yaml), [`values/commons-services.yaml`](values/commons-services.yaml) | ATI values (no secrets: Rancher shows release values). No host names: the charts derive them from `global.baseDomain`; the two settings they don't (ODK's `s3ServerUrl`, the Garage route host) are `{{ .Values.global.baseDomain }}` templates. Checked by rendering: identical output to spelling every host out |
| [`install/commons-secrets.sh`](install/commons-secrets.sh) | the 3 Secrets the charts read but don't create |
| [`install/commons.sh`](install/commons.sh) | `base` / `services`: sha check, then `helm upgrade --install`; `DRY=1` = server dry run |
| `ati-platform` 0.3.0 ([chart](charts/ati-platform/), [values](values/ati-platform.yaml)) | adds the Istio Gateway `istio-system/oan`, the Traefik Ingress `istio-system/oan`, and the Roles for commons-services' credentials sync in farmer/crop/live/da-registry |

## Decisions in these values

| | ATI | Staging |
|---|---|---|
| Domain | **`<name>-oan.ati.gov.et`** (until 2026-12-04 `*.oan.ati.gov.et`), cookie domain `.ati.gov.et`, set once in `values/domain.yaml` ([HOSTS.md](HOSTS.md)) | `*.qa.oanstaging.com`, spelled out in every values file |
| Web entry | ATI's Traefik (IngressClass `traefik`, 10.1.165.53) → Istio gateway (ClusterIP) → Gateway `istio-system/oan` | host nginx → Istio NodePort, Gateway `istio-system/staging` |
| PostgreSQL | commons-db VM (10.1.165.206) via `commons-postgresql` (ati-platform); bundled PostgreSQL off | bundled in `commons` |
| Object store | the 4 Garage VMs via `commons-garage` / `commons-minio` (ati-platform); bundled Garage, MinIO and the compat Service off; public route `garage-oan.ati.gov.et`; credentials sync to the 4 registry namespaces | bundled Garage + MinIO |
| Features | core (IAM, staff portal, Master Data, AWE, audit, partner management, consent manager, keymanager, WebSub) + **ODK Central** | all of those plus the ones below |
| Off on ATI | eSignet, mock identity system + mock identities, SoftHSM (only those two use it), IAM beneficiary portal (logs in through eSignet), Aggregation API + staff grant/secret, Consent partner portal, Superset, Inji Certify | eSignet, mock, bene portal, Aggregation, partner portal on |
| Databases created on commons-db | commons: `keycloak`, `odkdb`, `mosip_keymgr`; commons-services: `master_data`, `awe`, `iam`, `audit_manager`, `partner_management`, `consent_manager` (each its own user + generated password Secret) | + `superset`, `mosip_esignet`, `mosip_mockidentitysystem` |
| Consent OTP | delivery **off** (`CONSENT_MANAGER_OTP_PUBLISH_ENABLED: 'false'`, 8028 off) until SMS is decided | test copy to AWS S3 |
| Master Data seed | first install: geography **on** (empty DB), code lists on, **sample people off** | geo off (already loaded), samples on |
| Monitoring | no ServiceMonitors (no Prometheus operator) | |
| Image pulls | ECR images use `ecr-creds` on the `default` ServiceAccount (ati-platform refresher) | node IAM role |

**Public host names** (each `<name>-oan.ati.gov.et`, covered by `*.ati.gov.et`): `keycloak`, `kafka`, `garage`,
`odk-central`, `staff-portal`, `staff-iam`, `agent-iam`, `iam-staff-ui`, `master-data`, `master-data-ui`, `awe`,
`auditmanager`, `partner-management`, `partner-management-partner-api`, `consent-manager`, `consent-manager-partner`.
The registries add theirs ([HOSTS.md](HOSTS.md)).

## Before the certificate

Every workload installs and becomes ready without ATI's certificate and DNS, and the install jobs themselves use
in-cluster addresses. **Correction (found at install):** the IAM registration jobs call the IAM staff API, and IAM
calls Keycloak's admin API at the public address, so those registrations (and the hooks after them) wait for DNS +
certificate too. What waits for them:

- browsers: until the certificate, Traefik answers HTTPS with its own untrusted certificate (testing works past the
  browser warning, with a hosts-file entry until DNS exists);
- pod → public-name calls (Keycloak token URLs, ODK's OIDC login, presigned Garage URLs): need the OAN names →
  10.1.165.53 in the DNS the nodes use, **and** a publicly trusted certificate (in place for the `-oan` names);
- the farmer registry's after-install jobs (token from `https://keycloak-oan.ati.gov.et`): they need both too.

## Install (in order)

All commands from the repository root. `CP` / `REMOTE` run a command on a control-plane node, `DB` on the commons-db
VM, `HELM` / `KUBECTL` are helm/kubectl there (`sudo … --kubeconfig /etc/rancher/rke2/rke2.yaml`).

1. **Web entry and RBAC** (ati-platform 0.3.0): `DIFF=1 … environments/ati/install/ati-platform.sh` to review, then
   without `DIFF`. Adds Gateway + Ingress `istio-system/oan` and the 4 Roles/RoleBindings; nothing else changes.
2. **Secrets**: `CP=… DB=… environments/ati/install/commons-secrets.sh`. Creates `commons-postgresql` (from the
   commons-db VM's file), `commons-websub-encryption` and `consent-manager-otp-dev`; prints only key names and lengths.
3. **commons-base**: `DRY=1 REMOTE=… HELM=… environments/ati/install/commons.sh base`, then without `DRY`. Keycloak,
   Kafka (+ UI), Redis ×2, the 3 databases, realms `master` and `staff`.
4. **commons-services**: same with `services`. Waits for every pod, then runs the after-install jobs (Master Data seed,
   IAM registrations, credentials sync, Keycloak client URLs).
5. **Check**: all pods Ready; `helm list -n commons` both `deployed`; databases on commons-db; Secret `commons-minio`
   in farmer/crop/live/da-registry; Master Data published version; `curl -k --resolve <host>:443:10.1.165.53` on a few
   hosts (expect the app, not 404).

## After the first install

- `master-data.geoSeed.load.geo: false` in `values/commons-services.yaml` (later upgrades must not reload the
  geography): **done** after the 2026-12-01 install.
- **Change the staff realm's `admin` password** (keycloak-init creates `admin` / `admin`) in the Keycloak console,
  before any host is reachable from outside. keycloak-init leaves existing clients alone; after the first upgrade,
  check that it left the changed password alone too.
- Certificate: `install/tls-secret.sh` puts it in Secret `istio-system/oan-tls` (outside Helm, never in git) and
  `ingress.tlsSecretName: oan-tls` is set (ISTIO.md, "Certificate"). Done 2026-12-02 with ATI's `*.ati.gov.et`
  certificate, which did **not** cover the `.oan.` hosts; it does cover the `<name>-oan.ati.gov.et` names used since
  2026-12-04 (HOSTS.md).
  Then add an HTTP → HTTPS redirect.

## Points to review

| Point | Note |
|---|---|
| Keycloak `/admin` and the master realm | public through `keycloak-oan.ati.gov.et` like every host (ati-platform's `keycloak-oan` route, HOSTS.md); openg2p-test kept them VPN-only. Restrict at Traefik later if ATI wants |
| Kafka UI | `kafka-oan.ati.gov.et` (staff-realm login), as on staging |
| `staff-iam-oan.ati.gov.et` | carries both the IAM staff API and partner management's staff API (upstream chart quirk, same on staging): IAM wins the public route; registries reach partner management by its in-cluster name, so nothing breaks |
| Outbound internet | keymanager clones MOSIP config from github.com at start; images from Docker Hub, ghcr.io and ECR |
| Node disks | 28.5 GB per node for images: watch for DiskPressure after install |
| Traefik read timeout | Traefik 3 cuts requests at 60 s by default (large ODK uploads): ATI's cluster config |
