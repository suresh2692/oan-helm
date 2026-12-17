# Pula integration on oan-cluster (UAT)

Release **`oan-pula-integration`** in namespace **`farmer-services`**. The service takes Pula's (Mavuno) farmer batches
and sends them to the farmer registry (namespace `farmer`, release `farmer-registry`). This is the same chart as dev and
staging, where the oan-pula-integration Jenkinsfile deploys it.
Here it is installed by hand, like the other ATI releases, from the published package
`repository/oan-pula-integration-<version>.tgz`.

| File | What |
|---|---|
| [charts/oan-pula-integration](charts/oan-pula-integration/) | the chart, copied unchanged from oan-pula-integration `helm/oan-pula-integration` at the `staging` branch (2b88c26) |
| [values/oan-pula-integration.yaml](values/oan-pula-integration.yaml) | ATI values: in-cluster registry and Commons names, Keycloak `keycloak-oan.ati.gov.et`, realm `staff`, ECR pull through `ecr-creds` |
| [install/pula-secrets.sh](install/pula-secrets.sh) | starter Secret `farmer-services/oan-pula-integration` (does nothing if it exists) |
| [install/pula.sh](install/pula.sh) | checks the prerequisites, then `helm upgrade --install` (`DIFF=1`: diff only, `DRY=1`: server dry run) |

## What it installs (all in `farmer-services`)

| Pod | Kind |
|---|---|
| `oan-pula-integration-api` | Deployment + Service (ClusterIP 8010), the API Pula calls |
| `oan-pula-integration-worker` | Deployment, sends farmers to the registry |
| `oan-pula-integration-beat` | Deployment, always 1 |
| `oan-pula-integration-redis` | Deployment + Service, Celery broker |
| `oan-pula-integration-postgres-0` | StatefulSet + 5 Gi `harvester` volume, the service's own database |

No Ingress, no cluster-scoped object, and nothing in another namespace. At runtime the service only calls the farmer
registry's APIs, Commons (master data, AWE) and Keycloak. It reads the registry database through the read-only login
`pula_reader`.

## Effect on other namespaces

Only step 2 touches anything outside `farmer-services`: it upgrades **`ati-platform`** (namespace `infra`) with
`farmer-services` added to `ecr.namespaces`. The expected change is:

* the CronJob `infra/ecr-creds-refresh`: one more namespace in its list and description;
* new: Role and RoleBinding `ecr-creds-writer` in `farmer-services`;
* the ServiceAccount description annotation.

`install/ati-platform.sh` re-applies the **whole** release, which also holds the database proxy, db-router, the ingress
and the Commons aliases. So run it with `DIFF=1` first, and go on only if the diff shows nothing but the items above
and the chart version on the cluster is 0.10.0 (`helm list -n infra`). Anything else means the cluster and git
differ: stop and fix that first.

## Install

Run from the repository root. Set these as in the other ATI scripts:

```sh
CPN=<control-plane node, e.g. 10.1.165.114>
export CP="ssh $CPN"
export REMOTE="ssh $CPN"
export HELM="ssh $CPN sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml"
export KUBECTL="ssh $CPN sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
```

1. **Namespace.** ATI creates `farmer-services` in Rancher, in the farmer project or its own. Check it with
   `$KUBECTL get ns farmer-services`.
2. **ECR pull.** This needs the `ecr.namespaces` change in this PR. Then:
   ```sh
   DIFF=1 environments/ati/install/ati-platform.sh   # check: only the ECR items above
   environments/ati/install/ati-platform.sh
   $KUBECTL -n infra delete job ecr-creds-bootstrap --ignore-not-found
   $KUBECTL -n infra create job --from=cronjob/ecr-creds-refresh ecr-creds-bootstrap
   $KUBECTL -n infra logs job/ecr-creds-bootstrap --all-containers   # "upsert ecr-creds -> farmer-services"
   ```
   The values set `imagePullSecrets: [ecr-creds]`, so the default ServiceAccount does not need patching.
3. **Starter Secret.** Run `environments/ati/install/pula-secrets.sh`.
4. **Image tag.** Use the one staging runs, so nothing is rebuilt:
   ```sh
   aws ecr describe-images --region ap-south-1 --repository-name eoan/pula-integration/mavuno-import-api \
     --query 'sort_by(imageDetails,&imagePushedAt)[-3:].[imageTags,imageDigest]'
   ```
   You can also read the image of `farmer-services/oan-pula-integration-api` on the staging cluster.
5. **Install.**
   ```sh
   IMAGE_TAG=<tag> DIFF=1 environments/ati/install/pula.sh   # only new objects in farmer-services
   IMAGE_TAG=<tag> DRY=1  environments/ati/install/pula.sh
   IMAGE_TAG=<tag>        environments/ati/install/pula.sh
   ```
   Check it:
   ```sh
   $KUBECTL -n farmer-services get pods -l app.kubernetes.io/instance=oan-pula-integration
   $KUBECTL -n farmer-services exec deploy/oan-pula-integration-api -- \
     python -c "import urllib.request;print(urllib.request.urlopen('http://localhost:8010/mavuno/health').read())"
   ```
   The health check answers `"registry":"not configured"` until step 6 is done.
6. **Registry accounts.** These can be done after the install. Each one only adds something:
   * Keycloak (`keycloak-oan.ati.gov.et`, realm `staff`): a confidential client `pula-writer` with a service account,
     given the `farmer-registry-staff-portal` roles **Data Editor** and **Intake Officer**.
   * Partner Management: partner `pula-partner` with an RS256 public key, key id `pula-uat-1`, approved.
   * Registry database (`farmer_registry` on registry-db): a login `pula_reader` with the `SELECT` grants of
     oan-pula-integration `scripts/local_gen2_setup.sh`, reached through `db-router.db-proxy.svc.cluster.local:5432`.
   * Add `MAVUNO_GEN2_CLIENT_SECRET`, `MAVUNO_GEN2_REGISTRY_DATABASE_URL` and `MAVUNO_GEN2_SIGNING_PRIVATE_KEY_PEM` to
     `farmer-services/oan-pula-integration`. Keep the three keys already in it. Then run
     `$KUBECTL -n farmer-services rollout restart deploy`.

## Undo

```sh
$HELM uninstall oan-pula-integration -n farmer-services
$KUBECTL -n farmer-services delete pvc data-oan-pula-integration-postgres-0   # the database
```

To stop the ECR refresh too, remove `farmer-services` from `ecr.namespaces` and run `install/ati-platform.sh` again.
