# DA services and DA app UI on oan-cluster

The OAN DA services (Frappe: `da_services` with `oan_auth_service` and `oan_messaging_service`), their APISIX routes
and the DA app UI, installed as on the develop services cluster: three releases in namespace `da-app`. Not the DA
registry (release `da-registry`, namespace `da-registry`, [install/da.sh](install/da.sh)).

| Release | Chart (staging channel, pinned) | Values | Web address |
|---|---|---|---|
| `da-services` | `oan-da-services` ([pin](oan-da-services.chart)) | [values/da-services.yaml](values/da-services.yaml), [values/hosts/da-services.yaml](values/hosts/da-services.yaml) | `da-services-desk-oan` (Frappe desk, routed by ati-platform); site name `da-services-oan.ati.gov.et` |
| `da-services-gateway` | `oan-da-services-gateway` ([pin](oan-da-services-gateway.chart)) | [values/da-services-gateway.yaml](values/da-services-gateway.yaml) | `da-services-oan` (API) |
| `da-app-ui` | `oan-da-app-ui` ([pin](oan-da-app-ui.chart)) | [values/da-app-ui.yaml](values/da-app-ui.yaml) | `da-app-oan` |

Install: [install/da-app.sh](install/da-app.sh) (all three in order; `ONLY=<release>` for one, `DRY=1` for a
server-side dry run).

## Path of a request

```
browser -> ATI edge -> Traefik 10.1.165.53 (HTTPS ends, *.ati.gov.et certificate)
        -> Istio ingress gateway -> ati-platform route (values/ati-platform.yaml ingress.routes)
        -> api6-gateway/apisix-gateway:80 -> APISIX picks the route by Host (ApisixRoute / Ingress class apisix)
        -> da-services-frappe-gunicorn :8000, da-app-ui :3000

da-services-desk-oan (Frappe desk): ... -> Istio ingress gateway -> ati-platform route -> da-services-frappe :8080
```

The desk skips APISIX, as grievance's: the gateway chart's desk route answers only requests that APISIX itself sees as
HTTPS and redirects plain HTTP to HTTPS. HTTPS ends at Traefik here, so that redirect would loop; `desk.enabled` is false
in values/da-services-gateway.yaml. The UI calls the API host from the browser (`API_BASE_URL`), so CORS allows the UI's
origin only. The three names need A records → 10.1.165.53 in ATI's DNS (HOSTS.md).

## Differences from develop

| | develop (services-development) | ATI |
|---|---|---|
| Charts | `0.0.11-develop.*`, UI `0.0.1-develop.*` (Jenkins) | staging channel: service and gateway `0.0.11-staging.19`, UI `0.0.1-staging.11` |
| Entry | APISIX on the node's ports 80/443, wildcard certificate in APISIX | Traefik → Istio → APISIX; TLS ends at Traefik |
| Database | `oan-frappe-common-db` PostgreSQL in the cluster | service-db (.205) through `db-proxy/service-db`, as A2C and grievance |
| Sites volume | `nfs-csi` | `harvester-rwx` |
| Redis | volumes | no volumes (cache and queues only; Harvester RWO volumes did not mount after the 2026-12-07 rebuild) |
| Image pulls | node IAM role | `ecr-creds` (ati-platform, `ecr.namespaces`) |
| Login options | Keycloak staff (`agent`) | same, `-oan` names |
| Browser origins | UI + localhost | UI only |
| Desk route | APISIX (`desk`, HTTPS only) | Istio straight to `da-services-frappe:8080` |

## Secrets

| Secret | Made by |
|---|---|
| `oan-frappe-common-db` (`password`) | `install/da-app.sh` copies it from `a2c/oan-frappe-common-db` (the service-db `postgres` password) when missing |
| `ecr-creds` | ati-platform, once `da-app` is in `ecr.namespaces` |
| `oan-da-services-admin`, `oan-da-services-jwt` | the chart, on the first install; kept on upgrades |
| `oan-da-services-sentry` (`dsn`) | optional, by hand |

Frappe's `encryption_key` is created with the site and kept in `sites/da-services-oan.ati.gov.et/site_config.json` on
the sites volume: back it up with the database.

## Order

1. ati-platform with `da-app` in `ecr.namespaces` and the three routes (`install/ati-platform.sh`; values only, same chart
   version). Then `ecr-creds` appears in `da-app` at the next CronJob run, or at once with
   `kubectl -n infra create job ecr-creds-refresh-now --from=cronjob/ecr-creds-refresh`.
2. `install/da-app.sh`.
3. ATI's DNS for `da-app-oan`, `da-services-oan`, `da-services-desk-oan`.
4. Check: `curl -s https://da-services-desk-oan.ati.gov.et/api/method/ping`, then the UI.
