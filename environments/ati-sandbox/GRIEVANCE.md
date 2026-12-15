# Grievance service on oan-cluster

The OAN Grievance Service (Frappe: `oan_grievance_service` with `oan_auth_service` and `oan_messaging_service`), its
APISIX routes and its UI, installed as on the develop services cluster: three releases in namespace `grievance`.

| Release | Chart (staging channel, pinned) | Values | Web address |
|---|---|---|---|
| `grievance` | `oan-grievance-service` ([pin](oan-grievance-service.chart)) | [values/grievance.yaml](values/grievance.yaml), [values/hosts/grievance.yaml](values/hosts/grievance.yaml) | — (site name `grievance-service-oan.ati.gov.et`) |
| `grievance-gateway` | `oan-grievance-gateway` ([pin](oan-grievance-gateway.chart)) | [values/grievance-gateway.yaml](values/grievance-gateway.yaml) | `grievance-service-oan` (API, socket.io) |
| `grievance-ui` | `oan-grievance-ui` ([pin](oan-grievance-ui.chart)) | [values/grievance-ui.yaml](values/grievance-ui.yaml) | `grievance-oan` |

Install: [install/grievance.sh](install/grievance.sh) (all three in order; `ONLY=<release>` for one, `DRY=1` for a
server-side dry run).

## Path of a request

```
browser -> ATI edge -> Traefik 10.1.165.53 (HTTPS ends, *.ati.gov.et certificate)
        -> Istio ingress gateway -> ati-platform route (values/ati-platform.yaml ingress.routes)
        -> api6-gateway/apisix-gateway:80 -> APISIX picks the route by Host (ApisixRoute / Ingress class apisix)
        -> grievance-frappe-gunicorn :8000, grievance-frappe-socketio :9000, grievance-ui :3000

grievance-service-desk-oan (Frappe desk): ... -> Istio ingress gateway -> ati-platform route -> grievance-frappe :8080
```

The desk skips APISIX: the gateway chart's desk route answers only requests that APISIX itself sees as HTTPS and
redirects plain HTTP to HTTPS. HTTPS ends at Traefik here, so that redirect looped; `desk.enabled` is false in
values/grievance-gateway.yaml and ati-platform routes the desk host straight to Frappe's nginx.

APISIX (release `apisix` in `api6-gateway`) runs without host ports here and trusts `X-Forwarded-For` from the pod
network, so the client address and rate limits work through Traefik and Istio. The three names need A records → 10.1.165.53
in ATI's DNS, like the other OAN names (HOSTS.md).

## Differences from develop

| | develop (services-development) | ATI |
|---|---|---|
| Charts | `0.0.1-develop.*` (Jenkins) | staging channel: service and gateway `0.0.1-staging.21`, UI `0.0.1-staging.11` |
| Entry | APISIX on the node's ports 80/443, wildcard certificate in APISIX | Traefik → Istio → APISIX; TLS ends at Traefik |
| Database | `oan-frappe-common-db` PostgreSQL in the cluster | service-db (.205) through `db-proxy/service-db`, as A2C |
| Sites volume | `nfs-csi` | `harvester-rwx` |
| Image pulls | node IAM role | `ecr-creds` (ati-platform, `ecr.namespaces`) |
| Seed (demo) data | on | off |
| Login options | agent, staff, rbac, National ID (eSignet) | same, `-oan` names; National ID **disabled** (no eSignet on ATI) |
| Browser origins | UI + localhost | UI only |
| Desk route | APISIX (`desk`, HTTPS only) | Istio straight to `grievance-frappe:8080` |
| Redis | volumes | no volumes (cache and queues only; Harvester RWO volumes did not mount after the 2026-12-07 rebuild) |

## Secrets

| Secret | Made by |
|---|---|
| `oan-frappe-common-db` (`password`) | `install/grievance.sh` copies it from `a2c/oan-frappe-common-db` (the service-db `postgres` password) when missing |
| `ecr-creds` | ati-platform, once `grievance` is in `ecr.namespaces` |
| `oan-grievance-admin`, `oan-grievance-jwt`, `oan-grievance-secret-key`, `oan-grievance-ivr-frappe-credential` | the chart, on the first install; kept on upgrades |
| `oan-grievance-sentry` (`dsn`) | optional, by hand |

Frappe's `encryption_key` is created with the site and kept in `sites/grievance-service-oan.ati.gov.et/site_config.json`
on the sites volume: back it up with the database.

## Order

1. ati-platform with `grievance` in `ecr.namespaces` and the three routes (`install/ati-platform.sh`; values only, same chart version).
2. `install/grievance.sh`.
3. ATI's DNS for `grievance-oan`, `grievance-service-oan`, `grievance-service-desk-oan`.
4. Check: `curl -s https://grievance-service-oan.ati.gov.et/api/method/ping`, then the UI.
