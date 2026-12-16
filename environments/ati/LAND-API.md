# Land API (NRLAIS land lookups) on ATI

[oan-land-api-integration](https://github.com/Centre-for-Open-Societal-Systems/oan-land-api-integration) looks up the
farmer registry's lands in NRLAIS (the national land register) and sends what it finds back to the registry as signed
change requests through the registry's Partner API. On ATI it runs like dev and QA: release
**`oan-land-api-integration`** in namespace **`farmer-services`**, public address
**`https://nrlais-oan.ati.gov.et/v1/lookups`** only (like `https://nrlais.qa.oanstaging.com`; every other path 404s).
The dashboard and `/api/*` have no login, so they stay internal (`kubectl port-forward`, below).

Status: **installed 2026-12-16**, release revision 2 (`land-api` 0.1.2), all pods running; the setup Job made the
service-db database and login, the registry login, Keycloak client `nrlais-reader` and partner `nrlais-land-partner`
(key `nrlais-ati-3d7276ee154b`); a queue fill read the registry view (0 lands pending). The route answers through the
ingress (`/v1/lookups` 405 to GET, `/` 404). **Still needed:** the NRLAIS address and key (every lookup fails with
`Missing required env vars: LAND_SVC_NRLAIS_BASE_URL, LAND_SVC_NRLAIS_API_KEY` until then) and DNS for the name.

## What is installed

Chart [charts/land-api](charts/land-api/) (this folder's own chart, published to `repository/` like ati-platform and
garage-ui) wraps the service's chart, **unchanged**, in
[charts/land-api/charts/oan-land-api-integration](charts/land-api/charts/oan-land-api-integration/): the repository's
`helm/oan-land-api-integration` at commit `6f15f174` (develop, 2026-12-15). Values:
[values/land-api.yaml](values/land-api.yaml) (image, NRLAIS address, registry addresses) and
[values/land-api-mapping.yaml](values/land-api-mapping.yaml) (the repository's `mapping.yaml` at the same commit).

| Piece | What it is |
|---|---|
| Deployments `-api`, `-worker`, `-control`, `-beat`, `-redis` | the service's chart: UI/API (port 8000), the NRLAIS lookup worker, housekeeping worker, the scheduler (exactly one), Redis (memory only) |
| Image | `eoan/land-api-integration/land-api-service:0.1.0-develop.3` from ECR (Jenkins `farmer-services/oan-land-api-integration` build 3; the repository's tags are immutable, digest `sha256:584bd9d4…` recorded in the values; the service's chart can't take `tag@digest`: it puts the tag in a label), pulled with the namespace's `ecr-creds` (ati-platform, values `ecr.namespaces`); Redis `redis:7.4.12-alpine@sha256:7f7d30b7…` |
| Secret `oan-land-api-integration` | every key is an environment variable of the pods. Generated on the first install and kept: the service's database password, the registry login's password, `LAND_SVC_LOOKUP_API_KEY` (the API key `POST /v1/lookups` checks), the Keycloak client secret, the partner signing key (RSA). Written from the values: the database and Keycloak settings, the partner id and key id. Copied at each upgrade: `LAND_SVC_NRLAIS_API_KEY` from Secret `land-api-nrlais` |
| Job `oan-land-api-integration-setup` | pre-install and pre-upgrade hook, in the service's image ([files/land-api-setup.py](charts/land-api/files/land-api-setup.py)); idempotent; the pods start only after it succeeded. Below |
| VirtualService `farmer-services/oan-nrlais` (on Gateway `istio-system/oan`) | `nrlais-oan.<domain>`, prefix `/v1/lookups` only → `oan-land-api-integration-api:8000` |

Not used from the service's chart: its PostgreSQL (ATI's new block disks don't attach: ATI-HARVESTER-HOTPLUG; the
database is on service-db instead), its IAM-role ECR pull secret (ATI's nodes have no AWS role) and its VirtualService
(it names a dev gateway). The chart stops if any of them is turned on.

### What the setup Job does

| Where | What | As |
|---|---|---|
| service-db (.205), through `db-proxy/service-db` | login `land_api`, database `land_api_service_db` owned by it (PUBLIC revoked); signs in once as `land_api` to check | service-db's `postgres` (Secret `oan-frappe-common-db`) |
| registry primary (.204), through `db-proxy/registry-db` | login `oan_land_reader`, read-only (`default_transaction_read_only`), `SELECT` on the view `oan_land_enrichment_candidates` only; stops if the view is missing | the registry server's `postgres` (Secret `registry-db-admin`) |
| Keycloak, realm `staff` | client `nrlais-reader` (confidential, service account only), its service account holds `farmer-registry-staff-portal` / **Data Supervisor** (it reads change requests through the staff API) | master realm `admin` (Secret `commons-keycloak`) |
| Partner Management | partner `nrlais-land-partner` with the signing key's public half as key `nrlais-ati-<12 hex of the key's SHA-256>` (RS256), approved; a different active key is revoked | `commons-services-staff-portal` (as the registry's Partner API) |

Passwords reach PostgreSQL only as SCRAM verifiers computed in the Job, so no server log holds one. PgBouncer looks
passwords up at sign-in, so the new logins work at once with no VM change. The service reads the registry through
`db-proxy/registry-db-read` (the replica). The registry recreates the view with `CREATE OR REPLACE` and grants it to
`oan_land_reader` itself, so a registry upgrade keeps the access.

## The farmer registry side

Checked 2026-12-16 on ATI: the registry database has the view `oan_land_enrichment_candidates` and the data model
`NRLAIS_LAND_UPDATE` (the farmer release is `openg2p-farmer-registry` **1.0.2-develop.41**, from farmer-registry
`1d4051e7`, upgraded outside install/farmer.sh on 2026-12-11/12; FARMER.md and `farmer-registry.chart` still say
1.0.2-staging.5). That is enough for the land service. Not in that version: lookups of lands on forms still draft or
awaiting approval (farmer-registry `3b675c57`, 2026-12-13); the service's README asks for the land service to be
deployed before a registry that has it.

Not set on ATI's registry (optional, a farmer upgrade): `OAN_LAND_LOOKUP_ENABLED`, `OAN_LAND_LOOKUP_URL`
(`http://oan-land-api-integration-api.farmer-services.svc.cluster.local:8000`), `OAN_LAND_LOOKUP_API_KEY` (= the
Secret's `LAND_SVC_LOOKUP_API_KEY`) and `OAN_NRLAIS_*` on the celery worker and staff API: the staff UI's Validate
button and the minute-by-minute recheck of submitted forms (farmer-registry `farmer-extension/README.md`). Without them
the land service still works through its own hourly sweep of the view.

## Before the install, in order

1. **Namespace `farmer-services`**: created in Rancher (done 2026-12-16).

Steps 2 and 3 were done 2026-12-16 (ati-platform revision 18; the four Secrets in `farmer-services`).
2. **ati-platform** with `farmer-services` in `ecr.namespaces` ([values/ati-platform.yaml](values/ati-platform.yaml)):
   `DIFF=1 install/ati-platform.sh`, then without `DIFF`. Adds the CronJob's namespace and a Role + RoleBinding there;
   the Secret `farmer-services/ecr-creds` follows at the CronJob's next run (or trigger it: ECR-PULL.md).
3. **The admin Secrets**: `CP=... install/land-api-secrets.sh <reach the service-db VM>`: service-db's postgres
   password from the VM (`install/frappe-db-secret.sh`), and copies of `db-proxy/registry-db-admin`,
   `commons/commons-keycloak`, `commons/commons-services-staff-portal`. Key names and lengths are printed, no value.
4. **NRLAIS** (from ATI): the address in `values/land-api.yaml` (`LAND_SVC_NRLAIS_BASE_URL: https://<host>/pub-api/v1`:
   the version in the path, never the old `end_point_url`) and the key as Secret `farmer-services/land-api-nrlais`,
   key `api-key` (Rancher → Storage → Secrets → Create → Opaque). Can come after the install: until then every pod
   runs and each lookup fails with `Missing required env vars`; an upgrade then copies the key in. Check that the
   cluster reaches the NRLAIS host.
5. **DNS** (from ATI): `nrlais-oan.ati.gov.et` → 10.1.165.53 (ATI's `*.ati.gov.et` certificate covers it). Only for
   callers outside the cluster; the registry would use the in-cluster address.

## Install

```sh
REMOTE="ssh <cp>" HELM="ssh <cp> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
KUBECTL="ssh <cp> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
  DIFF=1 environments/ati/install/land-api.sh       # what would change (the setup Job left out); applies nothing
... environments/ati/install/land-api.sh            # the same without DIFF
```

The chart checks, on the cluster, the pull secret, the four admin Secrets, the database Services and the Gateway, and
stops before applying anything if one is missing. Then the setup Job runs (its log stays until the next upgrade:
`kubectl -n farmer-services logs job/oan-land-api-integration-setup`), then the pods.

## Checking it

```sh
kubectl -n farmer-services get pods -l app.kubernetes.io/instance=oan-land-api-integration
kubectl -n farmer-services logs deploy/oan-land-api-integration-worker --tail=50     # "Worker boot check failed" names what is missing
kubectl -n farmer-services exec deploy/oan-land-api-integration-worker -- python main.py status
kubectl -n farmer-services exec deploy/oan-land-api-integration-worker -- python main.py preview --limit 20   # writes nothing
kubectl -n farmer-services port-forward svc/oan-land-api-integration-api 8080:8000    # the dashboard, http://localhost:8080
curl -s -o /dev/null -w '%{http_code}\n' https://nrlais-oan.ati.gov.et/v1/lookups    # 405 (POST only) once DNS is in; / -> 404
```

## Operating

| Change | How |
|---|---|
| NRLAIS key changes | edit Secret `land-api-nrlais`, then `install/land-api.sh` (copies it in; the script restarts the pods when their Secret changed) |
| A newer service build | `image.tag` in `values/land-api.yaml` (the new build's tag; note its digest in the comment); if its chart changed, copy the new `helm/oan-land-api-integration` into `charts/land-api/charts/`, bump `charts/land-api` `version`, `install/publish-chart.sh land-api`; then `install/land-api.sh` |
| The mapping | `values/land-api-mapping.yaml` (keep it equal to the repository's `mapping.yaml` of the image's commit), `install/land-api.sh` |
| New signing key | delete key `LAND_SVC_PARTNER_SIGNING_PRIVATE_KEY_PEM` from Secret `oan-land-api-integration`, `install/land-api.sh`: a new key and key id, the old key revoked in Partner Management |
| An admin password changed | `install/land-api-secrets.sh` again (the copies follow their source) |

Rancher: the first install is **script only** (the admin Secrets and the mapping file). Later Rancher upgrades that keep
the stored values work; the mapping is in the stored values.
