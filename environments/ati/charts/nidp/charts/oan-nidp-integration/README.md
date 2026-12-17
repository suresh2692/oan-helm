# OAN NIDP Integration

OpenAgriNet (OAN) farmer profile dedup service, developed in the OAN
[oan-nidp-integration](https://github.com/Centre-for-Open-Societal-Systems/oan-nidp-integration) repository. It
checks farmers' national IDs with NIDP (Fayda) and, for the Gen 2 Farmer Registry, retries the farmers the registry
could not verify (`fayda_validated` not true): pending intakes are updated in the registry database, approved
farmers get a signed `NIDP_FAYDA_UPDATE` change request through the registry's Partner API.

| Source | GitHub repository |
| --- | --- |
| OAN application | [oan-nidp-integration](https://github.com/Centre-for-Open-Societal-Systems/oan-nidp-integration) |
| OAN Helm sources | [oan-helm](https://github.com/Centre-for-Open-Societal-Systems/oan-helm/tree/main/charts/oan-nidp-integration) |

## What it installs

| Resource | Values key | Default |
| --- | --- | --- |
| Deployment + Service (`<release>-api`, port 8001): the API and, in the same process, the background workers that are on | `api` | Enabled, 1 replica |
| PostgreSQL StatefulSet (`<release>-postgres`, 5 Gi): the service's own run logs and Gen 2 retry attempts | `postgres` | Enabled |
| ConfigMap `<release>`: settings | `env` | Always |
| ECR pull secret `oan-nidp-integration-ecr`: hook Job + CronJob every 6 hours, node IAM role | `ecrPullSecret` | Enabled |

There is no public route: the API has no login. Reach it with
`kubectl -n farmer-services port-forward svc/<release>-api 8001`; `GET /health` answers without touching a database.

## What it writes

Nothing outside its own PostgreSQL by default. Every background job that writes is off in `values.yaml`:

| Job | Switch | Writes |
| --- | --- | --- |
| Gen 2 retries | `FARMER_DEDUP_GEN2_BACKGROUND_ENABLED` | Registry DB `g2p_intake_form_farmers` (pending farmers); Partner API change requests (approved farmers) |
| Gen 2 auto-approval | `FARMER_DEDUP_GEN2_AUTO_APPROVE` | Approves this service's own change requests |
| Gen 1 dedup and approval | `FARMER_DEDUP_BACKGROUND_ENABLED`, `FARMER_DEDUP_APPROVAL_BACKGROUND_ENABLED` | A Gen 1 (Odoo) database, which these values do not configure |

Turn the Gen 2 retries on in the environment's values only once the registry accounts exist and it is agreed.

## Credentials

Nothing secret is in values. The Secret `existingSecret` (default `oan-nidp-integration`) is read with `envFrom`;
the delivery creates a starter one with `POSTGRES_PASSWORD`, and an administrator adds the rest:

| Key | Purpose |
| --- | --- |
| `POSTGRES_PASSWORD` | The bundled PostgreSQL (also given as `FARMER_DEDUP_SERVICE_DB_PASSWORD`) |
| `FARMER_DEDUP_GEN2_DB_DATASOURCE` | `postgresql+asyncpg://<user>:<password>@<host>:5432/<registry db>`; the login needs `UPDATE` on `g2p_intake_form_farmers` |
| `FARMER_DEDUP_GEN2_SIGNING_KEY_PEM` | RS256 private key of partner `nidp-dedup-partner`, mounted as `/secrets/gen2/key.pem` (optional) |
| `FARMER_DEDUP_GEN2_AWE_CLIENT_SECRET` | Only with `FARMER_DEDUP_GEN2_AUTO_APPROVE` |
| `FARMER_DEDUP_NIDP_GET_DATA_BY_ID_URL` and other NIDP settings | Set here or in values once the NIDP endpoint for the environment is known |

## Delivery

The oan-nidp-integration Jenkinsfile publishes
`379220350808.dkr.ecr.ap-south-1.amazonaws.com/eoan/nidp-integration/farmer-profile-dedup:<version>-develop.<build>`
and, on `develop`, deploys this chart from oan-helm `main`:

```sh
helm upgrade --install oan-nidp-integration charts/oan-nidp-integration -n farmer-services \
  -f environments/dev/values/oan-nidp-integration.yaml \
  --set image.tag=<version>-develop.<build> --set image.digest=<digest>
```

On `staging` (a merge from develop), nothing is built: the Jenkinsfile looks up the image develop published from
the same source tree (ECR tag `tree-<git tree hash>`) and deploys it to staging (QA) with
`environments/staging/values/oan-nidp-integration.yaml`, `--reset-values` and `--atomic`.

| | dev | staging (QA) |
| --- | --- | --- |
| Values | `environments/dev/values/oan-nidp-integration.yaml` | `environments/staging/values/oan-nidp-integration.yaml` |
| Jenkins credential (ServiceAccount farmer/farmer-ci) | `farmer-dev-kubeconfig` | `staging-farmer-kubeconfig` |
| Namespace and deployer rights | oan-pula-integration `ci/k8s/farmer-services-deploy-rbac.yaml` | `environments/staging/rbac/farmer-services-deployer-rbac.yaml` |
| Partner key id | `nidp-dev-1` | `nidp-staging-1` |

After a deploy: `kubectl -n farmer-services get pods -l app.kubernetes.io/instance=oan-nidp-integration`.
