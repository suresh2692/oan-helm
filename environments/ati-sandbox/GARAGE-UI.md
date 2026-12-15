# Garage UI: a read-only view of the object store (release garage-ui)

A web page to browse the Garage buckets and download files, at **`https://garage-ui-oan.ati.gov.et`**, with the
staff Keycloak login. It shows the buckets, their files and the cluster's health; it cannot change anything.
[Noooste/garage-ui](https://github.com/Noooste/garage-ui) **v0.14.0**, pinned by digest: its own chart
[charts/garage-ui](charts/garage-ui/) and release `garage-ui` in `infra`, installed after the platform and Commons
([values/garage-ui.yaml](values/garage-ui.yaml); defaults and comments in `charts/garage-ui/values.yaml`). ati-platform
keeps only the Service in front of the Garage VMs' admin API (values `garageAdmin`).

**Installed 2026-12-08**: release `garage-ui` revision 1 (first installed inside ati-platform 0.9.0, moved to its own
release the same day; ati-platform 0.10.0 revision 17 keeps Service `garage-admin`). Keycloak client, role, mapper and
group made by the Job; the page and the login redirect answer through the ingress. Open: the DNS record
`garage-ui-oan`, and the first users in `garage-ui-viewers`.

`garage-oan.ati.gov.et` itself is Garage's S3 API (for apps and signed download links), not a web page: opened in a
browser it answers `AccessDenied`. This UI is the page for people.

## Who can log in

Staff realm users with the client role **`viewer`** of client **`garage-ui`**: add them to the group
**`garage-ui-viewers`** (Keycloak admin console → realm `staff` → Groups → `garage-ui-viewers` → Members → Add member).
Everyone else is refused after login. Nobody is a UI administrator, and there is no password or token login.

The role can also be given to a user directly (Users → the user → Role mapping → Assign role → filter by clients →
`garage-ui` `viewer`): the UI sees the same claim either way. The group is the usual way because the list of who has
access is one place (the group's Members), adding or removing someone is a membership change, and a later change of
what viewers get is made once on the group. `oidc.viewerGroup: ""` stops the Job making the group (it never deletes
one). A change takes effect at the user's next login.

## How it is limited

| Layer | What it allows |
|---|---|
| Garage admin token (Secret `infra/garage-ui-admin-token`) | only `GetClusterHealth`, `GetClusterStatus`, `GetClusterStatistics`, `GetNodeInfo`, `GetNodeStatistics`, `ListBuckets`, `GetBucketInfo`, `ListKeys`, `GetKeyInfo`. Garage refuses every other admin call: no layout, bucket, key or token change |
| The UI's permissions (`accessControl`, chart garage-ui) | team `viewers` (claim `garage_ui_roles` contains `viewer`): list and read buckets and files, cluster and node status. Default deny for anyone else |
| Files | v0.14.0 reads a bucket with that bucket's own S3 key, which it fetches with `GetKeyInfo`; that key can write, so "read-only" for files is the UI's rule, not Garage's. The pod holds no more than what Secret `commons/commons-minio` already gives. With 0.15.0 (a read-only S3 key of its own, not released yet) drop `GetKeyInfo` from the scope and rotate the token |
| Downloads | signed links to `https://garage-oan.ati.gov.et` (the browser fetches the file from Garage directly) |

## Pieces

| Object | Made by |
|---|---|
| Deployment + Service `infra/garage-ui`, ConfigMap `infra/garage-ui-config` (config.yaml, no secrets) | garage-ui |
| Secret `infra/garage-ui`: session signing key (Ed25519) and the Keycloak client secret, generated on the first install and kept | garage-ui |
| VirtualService `istio-system/oan-garage-ui-oan` (the web address) | garage-ui |
| Keycloak (realm `staff`): client `garage-ui`, its role `viewer`, a mapper to the claim `garage_ui_roles`, group `garage-ui-viewers` with the role | Job `commons/garage-ui-keycloak` after every garage-ui install/upgrade (script `charts/garage-ui/files/garage-ui-keycloak.py`, signs in with `commons/commons-keycloak`); ConfigMap and the client-secret copy `commons/garage-ui-keycloak-client` |
| Service + EndpointSlice `infra/garage-admin` → the 4 Garage VMs' admin API (:3903) | ati-platform (`garageAdmin`, VM addresses from `vms`) |
| Secret `infra/garage-ui-admin-token` (key `token`) | [`install/garage-ui-token.sh`](install/garage-ui-token.sh), outside Helm: the token is created on a Garage VM and piped into the Secret |

The UI reaches the admin API from its pod through the workers' addresses, which the Garage VMs already let in on 3903
(`hosts/pg/pgbouncer/clients`). Its S3 calls and Keycloak calls go to the public names (in ATI's DNS, publicly trusted
certificate).

## Install

From the repository root, with the usual `REMOTE` / `HELM` / `KUBECTL` for a control-plane node (README). After
ati-platform (Service `infra/garage-admin`, the ingress Gateway) and Commons (Keycloak and its admin Secret): the chart
checks each on the cluster and stops before applying anything if one is missing.

1. `CP="ssh <cp>" environments/ati/install/garage-ui-token.sh ssh <garage-1>`: the token Secret. The chart refuses
   to install while it is missing. By hand instead (as on 2026-12-08): on any Garage VM, with all four up
   (`sudo garage -c /etc/garage.toml status`), `sudo garage -c /etc/garage.toml admin-token create --scope <SCOPE of
   the script> --quiet garage-ui-<date>`; it prints the token once. In Rancher: Storage → Secrets → Create → Opaque,
   namespace `infra`, name `garage-ui-admin-token`, key `token`, the token as the value (no space or line break).
   Then clear the terminal. Check: `garage admin-token list` shows the name and its scope.
2. `DIFF=1 environments/ati/install/garage-ui.sh`, then without `DIFF`.
3. Job `commons/garage-ui-keycloak` log: client, role, mapper and group created, "secret matches".
4. DNS: `garage-ui-oan.ati.gov.et` → 10.1.165.53 (ATI, as the other names).
5. Add the first users to `garage-ui-viewers`.

## Operating it

| Task | How |
|---|---|
| Rotate the Garage token | `ROTATE=1` with the same command as step 1: new token, Secret replaced, UI restarted, older UI tokens deleted in Garage |
| A setting (session length, permissions, log level) | values/garage-ui.yaml, `install/garage-ui.sh` (the pod restarts when config.yaml changes) |
| New garage-ui version | `image` (tag and digest) in values/garage-ui.yaml, read its CHANGELOG for config changes, `install/garage-ui.sh` |
| A chart change | `charts/garage-ui`, bump its `version`, `install/publish-chart.sh garage-ui`, commit, `install/garage-ui.sh` (or Rancher: Upgrade keeping the stored values) |
| Remove it | `helm -n infra uninstall garage-ui`. The objects stay (`resource-policy: keep`): delete them by hand, the Keycloak client in the console, and the token with `garage admin-token delete` |
| Logs | `kubectl -n infra logs deploy/garage-ui` (JSON); Keycloak setup: `kubectl -n commons logs job/garage-ui-keycloak` |

## From ati-platform 0.9.0 (once)

Until 0.10.0 the UI was part of ati-platform (`garageUi`). Moving it to its own release changes nothing that runs: the
same objects, Secrets and Keycloak client.

1. `install/ati-platform.sh` (0.10.0): the UI's objects leave the release but stay on the cluster
   (`resource-policy: keep`); the UI keeps running. Not from Rancher: the stored values have no `garageAdmin`.
2. `install/garage-ui.sh`: release `garage-ui` adopts them (`--take-ownership`). Its `DIFF` shows only description
   texts: the Secrets are read back from the cluster, so the session key and the client secret stay; the pod does not
   restart. The Job runs again and reports the client "updated", "secret matches".
3. Check: `kubectl -n infra get deploy garage-ui -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}'`
   prints `garage-ui`.

Done 2026-12-08: ati-platform revision 17 (it still lists every object of revision 15, plus `garage-admin`), then
`garage-ui` revision 1, which owns the 7 UI objects; the Job reported "updated" and "secret matches"; the UI pod was
not restarted.

