# ATI UAT sandbox (`oan-sandbox`): prod's setup on one VM

**What:** everything AWS staging runs on two servers (registry-qa: Commons + registries; services-qa: APISIX + Frappe
services) on ONE ATI VM, `oan-sandbox-01` (10.1.165.208, 16 vCPU / 62 GB), set up **the same way as ATI prod**
(`environments/ati`): same charts, versions, values, install scripts and host scripts. This folder is a copy of
`environments/ati` (branch `ati-onprem`, 980105f3, 2026-12-08); only what "one host" forces is changed, and each change
is marked `SANDBOX` where it is made. The prod documents (COMMONS.md, FARMER.md, PGBOUNCER.md, ...) apply as written,
with the differences below.

## Differences from prod

| | Prod (`environments/ati`) | Sandbox (here) |
|---|---|---|
| Kubernetes | Rancher-provisioned RKE2 on Harvester, 3 masters + 5 workers | RKE2 v1.35.8 + Rancher 2.15.1 on the VM itself, installed with openg2p-deployment `automation/production` (c87f82f, the openg2p-test load-test installer), all three roles on this host |
| Web names | `<name>-oan.ati.gov.et` | **`sandbox-<name>-oan.ati.gov.et`** (since 2026-12-15): `values/domain.yaml` hostPrefix `sandbox-` + hostSuffix `-oan`; `install/hosts-check.sh`, `tools/hosts-values.rb`, `install/farmer-app.sh` read hostPrefix (empty = prod's behaviour). Rancher: `sandbox-rancher-oan.ati.gov.et`. ATI's `*.ati.gov.et` certificate covers them |
| Web entry | Traefik (10.1.165.53) ends HTTPS -> Istio (ClusterIP) | nginx on the VM ends HTTPS (same certificate) -> Istio ingress NodePort 30080. ati-platform's Traefik Ingress object exists but nothing reads it (no Traefik); its Gateway `istio-system/oan` is the one in use |
| Names inside the cluster | ATI's DNS | CoreDNS answers `sandbox-*-oan.ati.gov.et` with 10.1.165.208 (`manifests/coredns-sandbox-names.yaml`, RKE2 HelmChartConfig), so the apps work before ATI's DNS has the records. Browsers still need ATI's DNS (or `ati-setup/tools/sandbox-rancher.sh`) |
| PostgreSQL | 4 VMs: registry-db-pri/-rep, commons-db, service-db | ONE PostgreSQL 16 on the VM (`hosts/pg/servers`: `sandbox-db`), same install script, PgBouncer and role check. ati-platform keeps prod's four names, all pointing at 10.1.165.208; no replica (5433 falls back to the primary) |
| PostgreSQL version | 16.15 | 16.16 (16.15 is gone from Ubuntu's archive) |
| PostgreSQL sizes | dedicated VMs (`50-openg2p-primary.conf` ...) | `50-openg2p-sandbox-db.conf`: shared_buffers 6GB, max_connections 500, 8 workers: a share of a VM that also runs every app |
| Kernel | `vm.overcommit_memory = 2` | **not set**: this VM is a Kubernetes node (kubelet wants 1; strict overcommit breaks container allocations). Huge pages 3260 for 6GB |
| Firewall | `hosts/pg/install.sh` and Garage's `install.sh` run `ufw allow 22/tcp` | removed: on this VM it would open SSH through ATI's public NAT. ufw here (from the installer): SSH only from the oan-aws-box bastion, everything else only from 10.0.0.0/8 |
| PgBouncer clients | ATI's server subnet 10.1.165.0/24 | the pod network 10.42.0.0/16 + the VM (pods reach the host unSNATed) |
| Garage | 4 VMs, 3 copies, 1.9 TB | one node, replication_factor 1, 60 GB data + 10 GB metadata (`hosts/garage/`, single-node versions of prod's scripts). One copy only: back it up if the data matters |
| Storage class | `harvester` | `nfs-csi` (default; NFS export on the VM) |
| ECR / credentials-sync namespaces | all app namespaces | only those installed so far (values/ati-platform.yaml): add each app's namespace when it arrives |
| Disks | per-VM volumes | one LVM VG `data` (vdb 300G + vdc 200G): pgdata 80G, rancher 120G, kubelet 30G, podlogs 20G, nfs 150G, garage-meta 10G, garage-data 60G, 30G free |

## How to run things

From the repository root, with a login to the sandbox open (`ati-setup/tools/ati-login.sh ati`). The control plane,
the database host and Helm are all the same VM. Use the space-free symlink to `ati-setup/tools/ati-ssh.sh` (the
scripts split these commands on spaces, and the repository path has one):

```sh
A=$HOME/.local/bin/ati-ssh
REMOTE="$A ati" HELM="$A ati sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" environments/ati-sandbox/install/<release>.sh
CP="$A ati" DB="$A ati" environments/ati-sandbox/install/commons-secrets.sh
hosts/pg/apply.sh sandbox-db check $A ati          # from environments/ati-sandbox
```

## Done (2026-12-14)

1. Host: Postgres the prod way (`hosts/pg/apply.sh sandbox-db install`: data checksums, C.UTF-8, huge pages, generated
   `postgres` password in /root/.openg2p, role check :8008), PgBouncer 1.22 (`hosts/pg/pgbouncer/apply.sh install`).
2. Helm 3.22.1 (`install/helm-cli.sh`); namespaces infra, db-proxy, commons (farmer existed).
3. `db-proxy/registry-db-admin`, `db-proxy/commons-db-admin` (`install/db-admin-secret.sh`).
4. `ati-platform` 0.10.0 revision 1: HAProxy (Postgres + Garage), router (setup Job done), commons aliases, Gateway,
   keycloak route, ECR CronJob (waiting for its key, below), Garage admin Service.
5. CoreDNS sandbox names (`manifests/coredns-sandbox-names.yaml`).
6. `commons/commons-minio` from Garage (`hosts/garage/commons-minio-secret.py`, on the VM itself); Commons Secrets
   (`install/commons-secrets.sh`); commons-base revision 1 (Keycloak, Kafka, Redis x2).
7. ECR: prod's read-only key (`infra/ecr-refresh-aws`, IAM user `OAN_ECR_READ`) copied from oan-cluster with the
   user's approval (server to server, never printed); bootstrap job run; `default` ServiceAccounts patched with
   `ecr-creds` in farmer, crop, live, da-registry, commons (ECR-PULL.md, "Add a namespace").
8. commons-services: revision 1 failed only at the credentials-sync hook (crop, live, da-registry did not exist);
   namespaces created, ati-platform revision 2 (their Roles + ECR), geography loaded once (`load.geo` true, then back
   to false as prod), revision 2 `deployed`, 28 pods ready, `commons-minio` in the 4 registry namespaces.
9. `install/db-check.sh`: commons-postgresql 5432/5433 and the router (master_data, awe, audit_manager) all reach
   `sandbox-db` through PgBouncer (PostgreSQL sees 127.0.0.1).
10. farmer: `install/farmer-secrets.sh`, `DRY=1 install/farmer.sh` passed; **farmer-registry revision 1 `deployed`**
    on the first run: 7 workloads, every hook (db-seed, dci-signing, reporting views, keycloak-init, IAM registration,
    sanity). `CHECK_FARMER=1 install/db-check.sh`: farmer_registry_user via registry-db 5432/5433 and the router ->
    sandbox-db through PgBouncer. Every web address answers through nginx with the certificate valid.
    VM after Commons + farmer: 8 % CPU, 36 % RAM (20.8 GB); images 47 GB of the 120 GB rancher volume.

## Done (2026-12-14/15): the rest of prod's set

11. Keycloak staff realm `admin`: password changed from keycloak-init's `admin`/`admin` to a generated one (Secret
    `commons/keycloak-staff-admin`, set by a one-off Job through Keycloak's admin API; `admin`/`admin` now refused).
    `ati-setup/tools/sandbox-rancher.sh keycloak-password` copies it.
12. crop (1.0.0-staging.60) and DA (1.0.1-staging.1): revision 1 `deployed` on the first run.
13. livestock (1.0.0-rc.484): revision 1 failed at its `lr-schema-migrations` hook: the migration script (in its image)
    runs psql with `PGOPTIONS=-c client_min_messages=...`, and PgBouncer refused the sign-in ("unsupported startup
    parameter in options"). Fix in `hosts/pg/pgbouncer/pgbouncer.ini`: `client_min_messages` added to
    `ignore_startup_parameters` (reload only). Revision 2 `deployed`. **Prod has the same PgBouncer file and has not run
    this hook yet (its livestock stopped at the IAM registration): apply the same line there before re-running it.**
14. Services, prod's pinned set: namespaces a2c, grievance, farmer-app, da-app; ati-platform revision 3 (prod's 8 service
    routes with sandbox names, ECR for the new namespaces); APISIX (`install/apisix.sh`, `apisix/`: openg2p-test's
    oan-apisix-gateway 0.0.1-develop.2 + etcd, Gateway API CRDs v1.2.1 as prod has through Traefik, trusts
    X-Forwarded-For from the pod network as prod); `oan-frappe-common-db` (`install/frappe-db-secret.sh`); storage
    `harvester-rwx` -> `nfs-csi`; literal `-oan.ati.gov.et` names in values -> `-sandbox-oan`.
15. Node pod limit: the default 110 was reached (A2C pods Pending, "Too many pods"): `--max-pods=240` in
    `/etc/rancher/rke2/config.yaml.d/50-max-pods.yaml` (the node's pod range is a /24), rke2-server restarted.
16. a2c (oan-a2c-service 0.0.1-staging.11) revision 2, grievance + gateway + ui, farmer-app + gateway, da-services +
    gateway + da-app-ui: all `deployed` (2026-12-15). The SSH login dropped during the first A2C run (Helm runs through
    it), so they were run ON the VM, detached: `install/run-on-vm.sh`. Checks through nginx: Frappe desks 200, UIs
    200/307, a real APISIX route on each API (farmer-app, grievance, DA services) 401 = reaches Frappe.
    VM after everything: 24 % CPU, 64 % RAM (37.5 GB).

## Rename to `sandbox-<name>-oan` (2026-12-15)

17. Naming changed from `<name>-sandbox-oan` to `sandbox-<name>-oan` (the user's naming): hostPrefix support added to
    the name tools, 242 names switched in values, CoreDNS pattern changed. Every release re-run on the VM in prod's
    order (`install/run-on-vm.sh ati-platform commons:base commons:services farmer crop livestock da a2c grievance
    farmer-app da-app`), the way prod renamed on 2026-12-04 (RANCHER.md, "Changing the domain"): Keycloak's issuer is
    `https://sandbox-keycloak-oan.ati.gov.et/realms/staff`, client URLs and IAM registrations rewritten by their hooks;
    the staff `admin` password survived. All releases `deployed`.
    - Rancher: `server-url` https://sandbox-rancher-oan.ati.gov.et; its Istio route answers the old
      `rancher-sandbox-oan` too until ATI's DNS has the new name (then drop it from the `rancher-ingress` release);
      `/etc/hosts` line added.
    - ati-platform keeps what it no longer renders (`resource-policy: keep`): the 9 old-name routes
      (`istio-system/oan-<name>-sandbox-oan`) were deleted by hand.
    - Grievance and DA services name their Frappe site after the public address, so the re-run made new sites
      (`sandbox-grievance-service-oan...`, `sandbox-da-services-oan...`); the old sites, their databases and roles were
      removed (no data in them). The farmer app's site is `farmer-app-service` and A2C's prod's `a2c-service.oan...`:
      unchanged.
    - farmer-app's `clear-cache` hook pod got no pull secret (the chart gives its hook pods none and its own
      ServiceAccount has none): `ecr-creds` added to the ServiceAccounts `farmer-app-frappe`, `a2c-frappe`,
      `grievance-frappe`, `da-services-frappe` (kubectl patch, like ECR-PULL.md's default ServiceAccounts; Helm keeps it).
      **Prod's farmer app has the same gap** for its next upgrade.
    - Checks: db-check (Commons, router, farmer) through PgBouncer; 41 names answer through nginx with the certificate;
      real API routes 401; VM 25 % CPU, 62 % RAM.

## Sandbox platform (2026-12-16/18)

18. github.com/Centre-for-Open-Societal-Systems/sandbox-platform, **the latest staging build, as on
    https://sandbox.qa.oanstaging.com**: chart oan-sandbox **1.0.0-staging.7** (oan-helm staging channel, source
    9d5a29b = the staging branch head on 2026-12-18, pin `oan-sandbox.chart`), release `oan-sandbox` in namespace
    **`sandbox-platform`**, address **https://sandbox-oan.ati.gov.et** (API under /oan; the user's name). Not in prod;
    values are QA's at 9d5a29b (`helm/environments/staging/oan-sandbox.yaml`) with the sandbox's database (service-db;
    the chart's dbInit makes `sandbox_db_oan` + role `sandbox`), the istio-system/oan route and ECR pull secrets:
    `values/oan-sandbox.yaml`, `install/sandbox-platform.sh`. As on QA: Keycloak off, the APISIX route sync ON
    (GATEWAY_ADMIN_TOKEN = the sandbox APISIX's `viewer` key, copied in the cluster from
    api6-gateway/apisix-admin-credentials; the install script checks secret.operatorKeys like QA's deploy-cluster.sh).
    - Web image: the API address is inlined at build time, so QA's image would call sandbox.qa.oanstaging.com. Rebuilt
      from 9d5a29b with the Jenkinsfile's arguments and `NEXT_PUBLIC_API_BASE_URL=https://sandbox-oan.ati.gov.et/oan`,
      on the Mac under Docker Desktop's Rosetta (QEMU crashed in Next.js; Rosetta needed a Docker restart to take
      effect), pushed as `eoan/sandbox-platform/oan-sandbox-web:1.0.0-staging.7-ati-sandbox`
      (sha256:00683ee7...); checked: linux/amd64, the sandbox address in the build, no QA address. The API image is
      QA's staging.7, unchanged.
    - Revision 2 `deployed` (revision 1 was staging.3, API only): API + web running, `/` 200 ("Open Agri Net —
      Developer Sandbox"), `/oan/health` 200 with the database up, certificate valid; CoreDNS pattern now also covers
      `sandbox-oan` (no middle part).
    - Next staging release: build its web image the same way (new tag), set both digests and the chart pin, re-run
      install/sandbox-platform.sh. Long term an ATI-sandbox target in sandbox-platform's Jenkinsfile would do the build
      on Jenkins' amd64 agents (their repo, their call); deployment stays a pull from here.

## Open

- **ATI DNS records**: the 42 names in [DNS-NAMES.txt](DNS-NAMES.txt), all A -> 10.1.165.208 (sandbox-rancher-oan included;
  only the old rancher-sandbox-oan exists). Inside the cluster they already resolve.
- WireGuard (UDP 51820 forwarded by ATI) for team members outside ATI's network.
- The rancher volume (container images) will need part of the VG's 30 GB free if more apps come.
