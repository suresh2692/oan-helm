# NIDP integration (Fayda checks) on ATI

[oan-nidp-integration](https://github.com/Centre-for-Open-Societal-Systems/oan-nidp-integration) is the farmer
profile dedup service. It checks farmers' national IDs with NIDP (Fayda) and retries the Gen 2 farmer registry's
farmers that NIDP could not verify on arrival. It writes what NIDP answers back to the registry: pending intakes
directly, approved farmers as signed change requests through the registry's Partner API.

On ATI it runs like dev and QA:
- release **`oan-nidp-integration`** in namespace **`farmer-services`**;
- **no public route**. Inside the cluster it is `http://oan-nidp-integration-api.farmer-services.svc.cluster.local:8001`;
- every job that writes is **off**, as on QA.

Status: **installed 2026-12-17**, release revision 1 (`nidp` 0.1.0).
- The setup Job made login `farmer_dedup` and database `farmer_dedup_service` on service-db.
- The pod started first time with no restarts; the service's migration ran in 0.14 s.
- `/health`, `/docs` and both `/status` pages answer.
- All three workers report "disabled".
- The signing key file is mounted (key id `nidp-ati-d0c27c0cc786`; not registered, because `gen2.accounts` is off).

## What is installed

Chart [charts/nidp](charts/nidp/) (this folder's own chart, published to `repository/` like land-api) wraps the
service's oan-helm chart, **unchanged**, in [charts/nidp/charts/oan-nidp-integration](charts/nidp/charts/oan-nidp-integration/):
oan-helm `main`, `charts/oan-nidp-integration` 0.1.0-dev.1 (pavanns, oan-helm #419; the same as the published
`oan-nidp-integration-0.1.0-dev.1.tgz`). Values: [values/nidp.yaml](values/nidp.yaml).

| Piece | What it is |
|---|---|
| Deployment and Service `oan-nidp-integration-api` | the service's chart: the API (port 8001) and, in the same process, the background workers that are switched on (none). One replica |
| Image | `eoan/nidp-integration/farmer-profile-dedup:0.1.0-develop.1`, pulled by digest `sha256:8095b585…`. This is the image QA runs: Jenkins `farmer-services/oan-nidp-integration` develop #1, which staging #1 deployed. Dev runs develop #2, a rebuild of the same source tree. Pulled with the namespace's `ecr-creds` (ati-platform, values `ecr.namespaces`) |
| Secret `oan-nidp-integration` | every key is an environment variable of the pod. Generated on the first install and kept: the service database's password, the registry login's password (only used when `gen2.accounts` is on) and the partner signing key (RSA, also mounted as the key file). Written from the values: the service database's address, the partner id and key id (`nidp-ati-<12 hex of the key's SHA-256>`), and with `gen2.accounts` the registry login's address |
| Job `oan-nidp-integration-setup` | a pre-install and pre-upgrade hook in the service's image ([files/nidp-setup.py](charts/nidp/files/nidp-setup.py)). Idempotent; the pod starts only after it succeeds. See below |

Not used from the service's chart:
- its PostgreSQL, because ATI's new block disks don't attach (ATI-HARVESTER-HOTPLUG); the database is on service-db instead;
- its IAM-role ECR pull secret, because ATI's nodes have no AWS role.

The chart stops if either is turned on. It also refuses:
- the built-in NIDP mock (it answers PROCESSED with made-up names for any ID, and the service writes them);
- auto-approval (it needs an AWE client this chart doesn't make);
- the Gen 2 retries without the registry accounts and NIDP's address.

### What the setup Job does

| Where | What | As | When |
|---|---|---|---|
| service-db (.205), through `db-proxy/service-db` | login `farmer_dedup`, database `farmer_dedup_service` owned by it (PUBLIC revoked); signs in once as `farmer_dedup` to check. The service creates its own tables at start | service-db's `postgres` (Secret `oan-frappe-common-db`) | always |
| registry primary (.204), through `db-proxy/registry-db` | login `oan_nidp_dedup`: SELECT on `g2p_intake_form_submissions`, `g2p_intake_form_farmers` and `g2p_register_farmers`; UPDATE on the Fayda columns of `g2p_intake_form_farmers` and on `g2p_intake_form_submissions.last_updated_at` only (the service locks the submission row FOR UPDATE, which needs an UPDATE grant on one column) | the registry server's `postgres` (Secret `registry-db-admin`) | `gen2.accounts: true` |
| Partner Management | partner `nidp-dedup-partner` (the only sender the registry's `NIDP_FAYDA_UPDATE` data model accepts) with the signing key's public half as key `nidp-ati-…` (RS256), approved; a different active key is revoked | `commons-services-staff-portal` (as the registry's Partner API) | `gen2.accounts: true` |

Passwords reach PostgreSQL only as SCRAM verifiers computed in the Job, so no server log holds one. PgBouncer looks
passwords up at sign-in, so the new logins work at once with no VM change.

The grants match what dev's accounts were given on 2026-12-16. The service's own docs list only "UPDATE on
g2p_intake_form_farmers", which is not enough.

## Before the install

1. **Namespace `farmer-services`, ati-platform with `farmer-services` in `ecr.namespaces`, the admin Secrets**: already
   done for the land API on 2026-12-16 (LAND-API.md, steps 1–3). NIDP reuses `oan-frappe-common-db` and, with
   `gen2.accounts`, `registry-db-admin` and `commons-services-staff-portal`. If an admin password changes, run
   `install/land-api-secrets.sh` again.

Nothing is needed from ATI while the retries stay off.

## Install

```sh
REMOTE="ssh <cp>" HELM="ssh <cp> sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml" \
KUBECTL="ssh <cp> sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml" \
  DIFF=1 environments/ati/install/nidp.sh       # what would change (the setup Job left out); applies nothing
... environments/ati/install/nidp.sh            # the same without DIFF
```

Before applying anything, the chart checks on the cluster that the pull secret, the admin Secrets and the database
Services exist, and stops if one is missing. Then the setup Job runs; its log stays until the next upgrade
(`kubectl -n farmer-services logs job/oan-nidp-integration-setup`). Then the pod starts.

## Checking it

```sh
kubectl -n farmer-services get pods -l app.kubernetes.io/instance=oan-nidp-integration
kubectl -n farmer-services logs deploy/oan-nidp-integration-api --tail=50      # migration, then each worker "disabled"
kubectl -n farmer-services port-forward svc/oan-nidp-integration-api 8001:8001  # then /health, /docs and the /status pages
```

## Turning the Gen 2 retries on (once agreed, as on dev and QA)

1. From ATI: NIDP's `getDataById` address, and confirm the cluster can reach it.
2. Check that ATI's farmer registry has the `NIDP_FAYDA_UPDATE` data model. The farmer release must include the
   registry's NIDP ingestion; ATI runs `1.0.2-develop.41`, from 2026-12-11.
3. In [values/nidp.yaml](values/nidp.yaml):
   - `gen2.accounts: true`;
   - `oan-nidp-integration.env.FARMER_DEDUP_NIDP_GET_DATA_BY_ID_URL: <address>`;
   - `FARMER_DEDUP_GEN2_BACKGROUND_ENABLED: "true"`.
4. `install/nidp.sh`. The setup Job makes the registry login and the partner. The Secret gains the registry address,
   and the script restarts the pod.

## Operating

| Change | How |
|---|---|
| A newer service build | `image.tag` and `image.digest` in `values/nidp.yaml` (the build's tag and digest, from its Jenkins log). If the oan-helm chart changed, copy the new `charts/oan-nidp-integration` into `charts/nidp/charts/`, update the `dependencies` version, bump `charts/nidp` `version` and run `install/publish-chart.sh nidp`. Then `install/nidp.sh` |
| New signing key | delete key `FARMER_DEDUP_GEN2_SIGNING_KEY_PEM` from Secret `oan-nidp-integration`, then `install/nidp.sh`. This gives a new key and key id; with `gen2.accounts`, the old key is revoked in Partner Management |
| An admin password changed | `install/land-api-secrets.sh` again (the copies follow their source) |

Rancher: the first install is **script only**, because the script checks the published package and restarts the pod
when its Secret changes. Later Rancher upgrades that keep the stored values work.
