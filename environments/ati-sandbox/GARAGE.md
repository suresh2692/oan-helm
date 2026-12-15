# Garage object store on 4 VMs (plan, 2026-11-30, not started)

Web view of the buckets for people (read-only, Keycloak login): [GARAGE-UI.md](GARAGE-UI.md).

OpenG2P `openg2p-commons-base` 2.3.4 replaced MinIO with **Garage** (S3-compatible). On staging and New Dev Garage runs
**inside** the cluster as the chart's StatefulSet `commons-garage` (one node, NFS volumes). On ATI it runs on **four
dedicated VMs**, 10.1.165.199–.202, as one Garage cluster, and the cluster reaches it the way it reaches PostgreSQL.
ATI is a fresh install: nothing is migrated from MinIO, but the consumer settings and pitfalls in the New Dev
MinIO → Garage runbook (20 Nov 2026) all apply.

## Manual or Helm?

| Part | How | Why |
|---|---|---|
| Garage on the 4 VMs | **Scripted install, not Helm**: `hosts/garage/install.sh` run once per VM, `hosts/garage/bootstrap.sh` once for the cluster. Pinned binary, systemd, ufw. Same approach as the PostgreSQL VMs | Helm only deploys into Kubernetes; these are plain VMs |
| Everything in Kubernetes that uses it | **Helm** (pinned): `openg2p-commons-base` with its own Garage and MinIO **off**, `commons-services` object-store settings pointed at the VMs, the S3 proxy and Services, the public S3 route | Same rule as the rest of the environment: plain Helm releases, visible in Rancher |
| Keys and the `commons-minio` Secret | Script: key created on a Garage VM, written straight into the Secret, never printed | No secret in git or in Helm values (Rancher shows values) |

The alternative, Garage inside the cluster from commons-base (one Helm release), would leave the four VMs unused and put
all files on `harvester` volumes of nodes with ~28.5 GB disks. Not recommended.

## Design

| | Plan |
|---|---|
| Version | Pinned to the Garage version OpenG2P's commons-base 2.3.4 uses (v2.2.0 on New Dev), static binary, checksum-verified, `apt`-free |
| Cluster | 4 nodes, **replication factor 3**, consistency `consistent`. Each VM its own zone (z1–z4), so every object is on 3 different VMs. Survives one VM down for reads and writes. Usable space ≈ (sum of data disks) ÷ 3 |
| Storage per VM | Data and metadata on separate LVM volumes (XFS), mounted at `/var/lib/garage/data` and `/var/lib/garage/meta`. Garage advises the metadata on SSD. Sizes: from the VMs' disks (step 1) |
| Ports | 3900 S3 API · 3901 RPC between nodes · 3903 admin (health `/health`, metrics `/metrics`). 3902 (static websites) off |
| Firewall (ufw) | 22; **3901 only from the other 3 Garage VMs**; 3900 and 3903 only from `hosts/pg/pgbouncer/clients` (the subnet 10.1.165.0/24 since 2026-12-07) (`hosts/workers-firewall.sh garage`; DB-SETUP.md, "Worker addresses") |
| Secrets | `rpc_secret` (shared by the 4 nodes), `admin_token`, `metrics_token`: generated on the first VM, copied VM to VM, kept in root-only files (`*_file` options), never printed |
| Reaching it from pods | Through the existing HAProxy DaemonSet (`db-proxy`): a new S3 frontend on 3900 (and 9000 for old MinIO clients) to the 4 VMs, **health-checked on `:3903/health`**, so a VM that is down is skipped. Plain Service endpoints would keep sending a quarter of requests to a dead VM |
| Names the apps expect | `commons-garage:3900` (OpenG2P 2.3.4 default) and the compatibility name `commons-minio:9000` (ODK backend, Crop partner API), both pointing at that proxy. Exact objects depend on whether `commons-services`' `objectStore` block can target an external Garage (staging inventory in progress) |
| Public S3 host(s) | Browsers and ODK Collect follow **presigned URLs**, so each public host the apps sign for (`garage.<domain>`, and the registries' `minio-<registry>.<domain>` on staging) gets an Istio route to the proxy. Unsigned requests must answer 403 |
| Region | Garage's `s3_region` set to what the OpenG2P/OAN clients sign with (to confirm from commons-base 2.3.4's Garage config), otherwise every signed request fails |

## Buckets and keys

| | |
|---|---|
| Buckets (OpenG2P's Garage init list) | `odk-central`, `default`, `documents`, `templates`, `import-files`, `export-files`, `openg2p-geo`, `novu`, `consent-evidence` |
| OAN service buckets | added as services arrive (New Dev: `a2c-webhook` for A2C) |
| Main key | read + write on all buckets → Secret `commons/commons-minio` (same Secret name and keys the chart's init Job would write), copied into each registry namespace by commons-services' credentials sync (needs `rbac/object-store-credentials-rbac.yaml`, as staging) |
| Read-only key | read on all buckets (reporting) |
| Per-service keys | only where a service needs its own (New Dev lost `cm-otp-publisher` and `a2c-otp-reader` in the migration; on a fresh install create them up front if those features are on) |
| ODK | `odk-central.s3BucketName: odk-central` and `s3ServerUrl` = the **public** Garage host (New Dev pitfalls 6.8 and 6.11) |

## Step 1 result: the 4 VMs (2026-11-30, read-only)

All four are identical and empty:

| | 10.1.165.199 / .200 / .201 / .202 |
|---|---|
| Hostname | were all `oan-minio`; **renamed 2026-11-30: .199 `garage-1`, .200 `garage-2`, .201 `garage-3`, .202 `garage-4`** (`hosts/set-hostname.sh`; cloud-init `preserve_hostname: true` keeps it across reboots) |
| OS | Ubuntu 24.04.4, kernel 6.8.0-136, KVM (Harvester), Intel Xeon (Granite Rapids) |
| CPU / RAM | 4 vCPU / 15.6 GiB, no swap |
| Disks | `vda` 15 GB root (12 GB free); **`vdb`–`vdf` 5 × 300 GB, blank** (no signatures, not mounted); `vdg` 1 MB = cloud-init config drive |
| Disk type | virtio reports every disk as rotational; SSD vs HDD backing unconfirmed (same question as the DB VMs) |
| Time / access | UTC, NTP synced; admin user with passwordless sudo; ufw inactive |
| Software | nothing installed or listening (no MinIO, Docker, Garage) |
| Outbound | `garagehq.deuxfleurs.fr` reachable (the v2.2.0 binary downloads) |

What OpenG2P's in-cluster Garage does (commons-base 2.3.4, `templates/garage/init-job.yaml`), mirrored on the VMs so
the charts see exactly what they expect:

| | Value |
|---|---|
| Version / engine | `dxflrs/amd64_garage:v2.2.0`, LMDB (newest Garage is v2.6.0; stay on OpenG2P's tested v2.2.0) |
| S3 region | **`us-east-1`** (the clients sign for it) |
| Keys | `garage-key`: read + write on all 9 buckets; `garage-readonly-key`: read on `default`, `documents`, `templates`, `export-files` |
| Secret `commons/commons-minio` | `root-user`, `root-password` (garage-key), `readonly-user`, `readonly-password` (garage-readonly-key) |

Binary checksum: Garage publishes no checksum file next to the binary, so the install compares it with the binary
inside the official `dxflrs/amd64_garage:v2.2.0` image (what OpenG2P runs).

### Disk layout (step 2, done 2026-11-30, `hosts/garage/disks.sh`)

| Per VM | |
|---|---|
| LVM | `vg_garage` over `vdb`–`vdf` (1.5 TB, linear). A disk added later joins online |
| Metadata | `lv_meta` **60 GiB**, XFS, `/var/lib/garage/meta` (LMDB; holds tens of millions of objects) |
| Data | `lv_data` **rest = 1.41 TiB (1.55 TB)**, XFS, `/var/lib/garage/data` |
| Garage capacity | 1.4 TB per node, equal on all four |
| Cluster usable | 4 × 1.4 TB ÷ 3 copies ≈ **1.9 TB** |

## Steps

1. **Inventory** the 4 VMs: done, above.
2. **Disks**: done on all four (above). Mounted and in fstab by UUID (`findmnt --verify` clean). Garage's systemd unit
   (step 3) will require both mounts.
3. **Install**: done 2026-11-30 on all four (`hosts/garage/install.sh`, `garage.toml.tmpl`, `garage.service`,
   `secrets.sh`; copies in `/root/openg2p-garage` on each VM):
   - binary v2.2.0, SHA-256 `ec761bb9…1aab` = the binary in `dxflrs/amd64_garage:v2.2.0` (image layer digest checked too);
   - user `garage`; `/etc/garage.toml`: lmdb, 1 MiB blocks, `replication_factor = 3`, `consistent`, zstd 1, region
     `us-east-1`, metadata snapshot every 6 h; systemd `garage.service` requires both volumes;
   - secrets generated on garage-1 and piped VM to VM, never printed: `/etc/garage/{rpc_secret,admin_token,metrics_token}`
     (garage, 600), identical on all four;
   - ufw on: 22; 3901 only from the other three Garage VMs; 3900 and 3903 only from the 5 workers (13 rules);
   - result: `garage` active, 3900/3901/3903 listening, no errors. `/health` = 503 until the layout exists (step 4).
   Node IDs (public, not secret): garage-1 `fad60a99…`, garage-2 `bbf1558d…`, garage-3 `19798a6e…`, garage-4 `39dc0fff…`.
4. **Form the cluster**: done 2026-11-30 (`hosts/garage/bootstrap.sh`, run on garage-1 with the 4 node IDs). Layout
   version 1: z1 garage-1, z2 garage-2, z3 garage-3, z4 garage-4, 1.4 TB each, 192 partitions per node, every partition
   on 3 distinct zones. **Effective capacity 1.9 TB.** `garage status`: 4 healthy nodes, v2.2.0; `/health` 200 on all four.
5. **Buckets and keys**: done 2026-11-30, same script (idempotent: a re-run changes nothing). The 9 OpenG2P buckets;
   `garage-key` RWO (read, write, owner) on all 9; `garage-readonly-key` R+O on `default`, `documents`, `templates`,
   `export-files`. Key secrets are not stored anywhere outside Garage: step 6 reads them with
   `garage key info <name> --show-secret` straight into Secret `commons/commons-minio`.
6. **Kubernetes (Helm)**: done 2026-11-30 except the public route.
   - Release `ati-platform` revision 1 (`charts/ati-platform`, `values/ati-platform.yaml`, `install/ati-platform.sh`):
     Services `infra/garage-1..4` (3900, 3903); HAProxy frontend `garage_s3` on **3900 and 9000**, `balance leastconn`,
     each node health-checked on `:3903/health` (all 4 UP on all 5 HAProxy pods); Service `db-proxy/garage`;
     ExternalNames **`commons/commons-garage:3900`** and **`commons/commons-minio:9000`** → it. The release also adopted
     the DB Services, the PostgreSQL proxy and the ECR refresher; HAProxy rolled one node at a time, PostgreSQL
     backends unchanged.
   - Secret **`commons/commons-minio`** (`root-user`/`root-password` = garage-key, `readonly-user`/`readonly-password` =
     garage-readonly-key) written by `hosts/garage/commons-minio-secret.py` on garage-1 piped into `kubectl apply
     --server-side` on the control plane: never printed or stored elsewhere. Re-run the same pipe after rotating a key.
   - S3 round trip from a pod in `commons` through **both** names: garage-key sees 9 buckets; 1 MiB put/get with
     matching SHA-256, delete; read-only key lists but cannot write. Bucket left empty.
   - Still to do, with the Commons install: commons-base `garage.enabled: false`, `minio.enabled: false`;
     commons-services `objectStore.enabled: true`, `compatService.enabled: false` (ati-platform owns `commons-minio`),
     `credentialsSync` to the registry namespaces; the **public S3 route** (`objectStore.route`) once the domain is known.
7. **Verify**: `garage status`, `garage bucket list`; put/get/delete from a pod through the proxy; a presigned GET
   through the public host from outside (200), unsigned (403); **stop one VM** and repeat put/get; start it again and
   check it catches up.
8. **Record** the result here and in `README.md`.

## Open decisions

1. Disk layout and capacity per VM (after step 1). Is any disk SSD for metadata?
2. ATI's domain, and so the public S3 host names (with the Istio/HTTPS decision).
3. Backups: Garage's 3 copies protect against a VM failure, not against deletion. Pick a backup target (e.g. a nightly
   `rclone` copy to separate storage).
