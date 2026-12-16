# Web addresses: `<name>-oan.ati.gov.et`

**Decided 2026-12-04:** every OAN web address is `<name>-oan.ati.gov.et` (`keycloak-oan.ati.gov.et`,
`farmer-registry-oan.ati.gov.et`, ...), not `<name>.oan.ati.gov.et`. Each name is one label under `ati.gov.et`, so
ATI's `*.ati.gov.et` certificate covers it. That certificate is already in Secret `istio-system/oan-tls` (installed
2026-12-02, [ISTIO.md](ISTIO.md)); `*.oan.ati.gov.et` would have needed a new certificate, because a wildcard covers
exactly one label.

**State (2026-12-05 10:51 UTC):** **switched**: ati-platform 0.8.0 (revision 11), Commons and the farmer registry on
2026-12-04; crop, livestock and DA on 2026-12-05. The cluster serves only the `<name>-oan` names; ATI's certificate
verifies on them. **ATI's DNS has all 32 names** (checked 2026-12-05 on 10.1.10.30/.35/.40 and from the pods).
Step 5 done for Commons and farmer: `commons-services` revision 4 and `farmer-registry` revision 4 are `deployed`,
every hook ran, and Keycloak opens its login form for the farmer portal, AWE and the consent manager. Crop, livestock
and DA are still Helm status `failed` at their IAM registration hooks (their run at 07:36 UTC came before DNS): step 5
for them is `install/crop.sh`, `install/livestock.sh`, `install/da.sh` again.

## What follows from it

| | |
|---|---|
| DNS | one A record per name in ATI's internal DNS (zone `ati.gov.et`), each → 10.1.165.53 (Traefik). No wildcard: `*.ati.gov.et` is ATI's whole domain |
| Certificate | ATI's `*.ati.gov.et` (in place). `install/tls-secret.sh` checks it covers `keycloak-oan.ati.gov.et` |
| Login cookie domain | `.ati.gov.et`: the only parent the OAN names share. Browsers send the OAN session cookies to every `*.ati.gov.et` site they open, so ATI's other sites on that domain can receive them |
| Traefik Ingress + Istio Gateway | `*.ati.gov.et` (ati-platform). Only the names DNS sends to 10.1.165.53 arrive, i.e. the OAN names |
| Keycloak's chart route | openg2p-commons-base fixes its own Keycloak Gateway + VirtualService as `keycloak.<domain>` in its templates (no value). `keycloak-oan` is routed by ati-platform (`ingress.routes`, VirtualService `istio-system/oan-keycloak-oan`); the chart's own `keycloak.ati.gov.et` route stays, unused (no DNS) |

## Where it is set

| File | What |
|---|---|
| [`values/domain.yaml`](values/domain.yaml) | `global.baseDomain: ati.gov.et`, `global.hostSuffix: "-oan"`: the only place. Passed first to every release |
| [`values/hosts/`](values/hosts/) `commons-base.yaml`, `commons-services.yaml`, `farmer.yaml`, `crop.yaml`, `livestock.yaml`, `da.yaml` | per release: every chart value that holds a web address, as `<name>-oan.{{ .Values.global.baseDomain }}`. Written by the tool below from the pinned chart's own defaults; only values that change what the release renders. Passed after `domain.yaml`, before the release's values |
| [`tools/hosts-values.rb`](tools/hosts-values.rb) | writes a `values/hosts/` file (local `helm template` only, no cluster): `ruby tools/hosts-values.rb <chart archive> <release> <namespace> <values file> > values/hosts/<file>` |
| [`install/hosts-check.sh`](install/hosts-check.sh) | run by `install/commons.sh` and `install/farmer.sh` before Helm changes anything: renders the release and **stops** if any web address under the domain is not `<name>-oan` (prints only the names) |
| `values/commons-services.yaml`, `values/farmer.yaml` | the few web addresses those files set themselves (Garage route and S3 endpoint, IAM staff UI client URLs, farmer image policy), written `garage-oan.{{ .Values.global.baseDomain }}` etc. |
| `values/crop.yaml`, `values/livestock.yaml`, `values/da.yaml` | these spell out every web address themselves, as `<name>-oan.{{ .Values.global.baseDomain }}`; so their `values/hosts/` files are empty (`{}`) for the pinned chart versions, kept so a new chart version is checked and filled the same way |
| `values/ati-platform.yaml` | `ingress.routes`: the `keycloak-oan` route |

Proof (2026-12-04, local renders of the pinned charts, before vs after): in `commons`, `commons-services` and
`farmer-registry` every web address changes from `<name>.oan.ati.gov.et` to `<name>-oan.ati.gov.et` (including the
two login-provider Secrets), the cookie domain from `.oan.ati.gov.et` to `.ati.gov.et`, and nothing else changes
except Keycloak's chart route (above) and the stamps of two hooks, which make those hooks run again. ati-platform:
only `*.oan.ati.gov.et` → `*.ati.gov.et` and the new `keycloak-oan` route.

**New chart version or a new registry:** run the tool for it (and add the `-f values/hosts/<file>` to its install
script, as in `install/farmer.sh`). If it is forgotten, the install script stops and lists the names.

## The names (all in the cluster)

| Release | Names (each `<name>-oan.ati.gov.et`) |
|---|---|
| `commons` | `keycloak`, `kafka` |
| `commons-services` | `staff-iam`, `agent-iam`, `iam-staff-ui`, `staff-portal`, `awe`, `master-data`, `master-data-ui`, `consent-manager`, `consent-manager-partner`, `partner-management`, `partner-management-partner-api`, `auditmanager`, `odk-central`, `garage` |
| `farmer-registry` | `farmer-registry`, `staff-farmer`, `partner-farmer`, `idgenerator-farmer` |
| `cropsown-registry` | `crop-registry`, `staff-crop`, `partner-crop`, `idgenerator-crop` |
| `livestock-registry` | `livestock-registry`, `staff-livestock`, `partner-livestock`, `idgenerator-livestock` |
| `da-registry` | `da-registry`, `staff-da`, `partner-da`, `idgenerator-da` |
| `grievance`, `grievance-gateway`, `grievance-ui` | `grievance-service`, `grievance-service-desk`, `grievance` (through APISIX, [GRIEVANCE.md](GRIEVANCE.md); not in the 32 below, requested separately) |
| `da-services`, `da-services-gateway`, `da-app-ui` | `da-services`, `da-services-desk`, `da-app` (DA services and UI, not the DA registry; through APISIX, [DA-APP.md](DA-APP.md); not in the 32 below, requested separately) |

32 names. The DNS request for ATI is these, as A records → 10.1.165.53 (all in ATI's DNS since 2026-12-05).

The Garage UI (release `garage-ui`, [GARAGE-UI.md](GARAGE-UI.md)) adds `garage-ui` (`garage-ui-oan.ati.gov.et`): one more
A record → 10.1.165.53, not requested yet.

The land API (release `oan-land-api-integration`, [LAND-API.md](LAND-API.md)) adds `nrlais` (`nrlais-oan.ati.gov.et`,
only `POST /v1/lookups`): one more A record → 10.1.165.53, not requested yet.

The farmer app backend (FARMER-APP.md, installed 2026-12-08) adds `farmer-app-service` (its API, routed by ati-platform
to APISIX) and `farmer-app-service-desk` (its Frappe desk), each `-oan.ati.gov.et`: two more A records, not in ATI's DNS
yet. Grievance's and DA's names were not in ATI's DNS either on 2026-12-08.

A2C (`install/a2c.sh`) does not use `global.baseDomain` and has no public route: `a2c-service.oan.ati.gov.et` in
`values/oan-a2c-service.yaml` is the Frappe site's name (the site created in its database; nginx picks the site by
it), left as it is. Renaming it means renaming the Frappe site, so decide it with A2C's owners.

## Switching the cluster (done 2026-12-04/05; kept for reference and for step 5)

From the repository root, with the usual `REMOTE`/`HELM` (and `KUBECTL` for farmer) for a control-plane node. Nothing
on the VMs changes (Garage and PostgreSQL know no web address).

1. `environments/ati/install/ati-platform.sh`: 0.8.0. Ingress and Gateway become `*.ati.gov.et`, route
   `keycloak-oan` added. From here the old `.oan.` names get no route (they had no DNS anyway).
2. `environments/ati/install/commons.sh base`: Keycloak's public name (`KC_HOSTNAME`, so the token issuer) becomes
   `keycloak-oan.ati.gov.et` (Keycloak restarts); its client-setup Job runs again (its name carries a hash of the
   new redirect URIs) and writes them.
3. `environments/ati/install/commons.sh services` (nothing to delete first: the IAM registration Job's name carries the
   release revision, `...-register-3`, so each upgrade makes a new one): every
   Commons service gets the new names; the client-setup Jobs run again; the issuer-sync and public-client-URL hooks
   run again. Helm status stays `failed` (IAM registrations) until DNS.
4. `environments/ati/install/farmer.sh`: farmer's routes, links and Keycloak client. Status stays `failed` (IAM
   registration hook) until DNS. The same for `crop.sh`, `livestock.sh`, `da.sh` where those registries are installed.
5. After ATI's DNS records: run 3 and 4 again: the IAM registrations,
   db-seed, sanity and reporting-views hooks run; both releases end `deployed` (Commons and farmer: done
   2026-12-05, revision 4).

Until step 5, two things lag behind besides the IAM registrations. `commons-services` runs its after-upgrade Jobs
in order and stops at the first failure: the IAM registrations (20) failed without DNS, so
`keycloak-public-client-urls` (30: writes the `-oan` return addresses into Keycloak's staff clients) and
`configmap-change-pod-rollout` (40: restarts pods whose ConfigMap changed) did not run. So Keycloak refused the AWE
and consent manager UIs' `-oan` return addresses (`Invalid parameter: redirect_uri`), and those two UIs kept serving
the old Keycloak address: their `config.json` is a `subPath` mount, read only when the pod starts. Both cleared with
the successful run.

Checks after step 4 (before DNS, from a control-plane node, forcing the address):
`curl -s --resolve keycloak-oan.ati.gov.et:443:10.1.165.53 https://keycloak-oan.ati.gov.et/realms/staff` answers
with the realm and issuer `https://keycloak-oan.ati.gov.et/realms/staff`, and the certificate verifies with no `-k`;
the same for `staff-portal-oan` and `farmer-registry-oan`.

Optional: run `install/tls-secret.sh` again with the same certificate files, only to refresh the Secret's description
(it still says `*.oan.ati.gov.et`).

Users log in again after the switch (tokens carry the old issuer).

On 2026-12-04 step 3 first hit Helm's 30 min timeout: the keymanager's rolling update started the new pod on another
worker while the old pod held its ReadWriteOnce volume. Fixed in values (`keymanager.updateStrategy: Recreate`); the live
Deployment was switched to Recreate once with `kubectl patch` (`$retainKeys`, the same value), because Helm's own patch
from RollingUpdate to Recreate is refused while the old `rollingUpdate` settings stay. Later upgrades need nothing.
