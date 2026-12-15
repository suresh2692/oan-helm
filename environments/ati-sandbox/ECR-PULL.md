# oan-cluster: pulling private ECR images

**Done 2026-11-30**, following the ATI platform's ECR read-access runbook (`ECR-READ-SETUP-RUNBOOK.md`, kept with the ATI platform files outside this repo). The OAN images (farmer,
crop, live, DA registries) live in our private ECR `379220350808.dkr.ecr.ap-south-1.amazonaws.com`. ATI's nodes have no
AWS identity, so the cluster logs in with a read-only IAM key and refreshes the login itself.

```
Secret infra/ecr-refresh-aws          CronJob infra/ecr-creds-refresh (every 8 h)         Secret ecr-creds
(IAM user OAN_ECR_READ key)   ──►   aws ecr get-login-password → 12 h token   ──►   in farmer, crop, live, da-registry
                                                                                          │
                                                       default ServiceAccount there lists it as imagePullSecret
```

| Piece | Value |
|---|---|
| Home namespace | **`infra`** (CronJob, its ServiceAccount, the IAM key Secret) |
| Target namespaces | `farmer`, `crop`, `live`, `da-registry`, `commons` (added 2026-11-30), `identitygovernance` (added 2026-12-07) (Role + RoleBinding `ecr-creds-writer` in each: secrets only, no ClusterRole) |
| IAM user | **`OAN_ECR_READ`**: AWS-managed `AmazonEC2ContainerRegistryReadOnly`, `…PullOnly`, `AmazonElasticContainerRegistryPublicReadOnly`. One active key (2026-07-15), **shared with the ATI gen2 platform** (same platform secrets file, outside git) |
| Schedule | `0 */8 * * *` (UTC), so a missed run still leaves a valid token |
| Images | `amazon/aws-cli:2.36.43`, `alpine/k8s:1.35.10` (Docker Hub; the runbook's `bitnami/kubectl` tags no longer exist) |
| How pods use it | each target namespace's **`default` ServiceAccount** has `imagePullSecrets: [ecr-creds]` (runbook step 6B). The registry charts don't create their own ServiceAccounts (`serviceAccount.create: false`), so every pod and hook job picks it up |
| Where defined | Helm release `ati-platform`: `charts/ati-platform/templates/ecr-refresh.yaml`, namespaces in `values/ati-platform.yaml` → `ecr.namespaces` (no secrets in it) |

The IAM key was applied with a server-side apply, so it isn't copied into a `last-applied-configuration` annotation,
and it was never printed.

## Verified (2026-11-30)

- Key: identity `arn:aws:iam::379220350808:user/OAN_ECR_READ`, token minted, `describe-images` on the farmer repo OK.
- ECR reachable from the nodes: `ecr.`, `api.ecr.` and `379220350808.dkr.ecr.` `ap-south-1.amazonaws.com:443`.
- Bootstrap job: `upsert ecr-creds -> farmer / crop / live / da-registry`, all `kubernetes.io/dockerconfigjson` for the
  ECR server.
- Real pull: a pod in `farmer` with **no** pull-secret override pulled
  `eoan/farmer-registry/staff-api-1.2.2-rc.625:1.0.0-staging.63` and ran to `Succeeded` (deleted afterwards).

## Operating it

`kubectl` / `helm` run on a control-plane node (e.g. 10.1.165.114): `sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml …`, `sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml …` (helm v3.22.1).

```sh
# refresh now (e.g. after rotating the key)
kubectl -n infra delete job ecr-creds-bootstrap --ignore-not-found
kubectl -n infra create job --from=cronjob/ecr-creds-refresh ecr-creds-bootstrap
kubectl -n infra logs job/ecr-creds-bootstrap --all-containers     # "upsert ecr-creds -> <ns>" per namespace
# health
kubectl -n infra get cronjob ecr-creds-refresh; kubectl -n infra get jobs
```

- **Add a namespace** (e.g. A2C, DA services): add it to `ecr.namespaces` in `values/ati-platform.yaml`, run
  `install/ati-platform.sh` (Role, RoleBinding and the CronJob list follow), run a bootstrap job, then
  `kubectl -n <ns> patch serviceaccount default -p '{"imagePullSecrets":[{"name":"ecr-creds"}]}'`.
  Pods pick the secret up when they are created; restart anything already stuck in `ImagePullBackOff`.
- **Rotate the key:** create a new key for `OAN_ECR_READ`, update the ATI platform secrets file (outside git), re-apply the Secret the same
  way (python → `kubectl apply --server-side`), run a bootstrap job, then delete the old key in IAM. The ATI gen2
  platform uses the same key: update both before deleting the old one. A separate IAM user per cluster would let one be
  revoked without the other.
- **If pulls fail after ~12 h:** the CronJob isn't running; check `kubectl -n infra get cronjob,jobs` and the
  `write-secret` logs. Other symptoms: the runbook's Troubleshooting table.
- **Teardown:** the runbook's Teardown section with `HOME_NS=infra`.
