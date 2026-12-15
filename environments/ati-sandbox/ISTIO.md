# oan-cluster: Istio (minimal: ingress gateway only)

**Done 2026-11-30.** Istio **1.31.4** as three **plain Helm releases** (`helm upgrade --install`, pinned version), run by
[`install/istio.sh`](install/istio.sh) with the values in [`values/istio/`](values/istio/). Nothing reconciles or
upgrades them: they change only when that script (or Rancher → Installed Apps → Upgrade) is run. It is only the
cluster's **front door** for the OpenG2P/OAN charts, which publish their web addresses as Istio Gateway +
VirtualService objects. No sidecars, no mesh, no tracing.

> History: first installed the same day through RKE2's Helm controller (`HelmChart` objects in kube-system). That
> controller would re-apply its own copy of the values, so it was removed (deleting each HelmChart uninstalled its
> release) and the three releases were installed again with plain Helm. Istio carried no traffic yet; the 15 CRDs were
> kept by the chart (`helm.sh/resource-policy: keep`) and taken back by the new `istio-base` release.

| Piece | Value |
|---|---|
| Version | 1.31.4 (Nov 6 2026): latest 1.31 patch, no known CVEs, supports Kubernetes 1.35; **supported until ~Mar 2027**: move to 1.32.x before then |
| Charts | `base`, `istiod`, `gateway` from `https://blob.istio.io/istio-release/charts` (Istio's repo moved; the old `istio-release.storage.googleapis.com` stops at 1.30.8) |
| How installed | `helm upgrade --install` of `istio-base` (chart `base`), `istiod`, `istio-ingressgateway` (chart `gateway`) into `istio-system`, each `--wait`, from `helm` v3.22.1 on the control-plane node 10.1.165.113 (`/usr/local/bin/helm`, checksum-verified). Values are read from `environments/ati/values/istio/*.yaml` (on stdin), so they never drift from the files here. Rancher lists the releases under Installed Apps (choose **All Namespaces** or `istio-system`: the default "Only User Namespaces" filter hides `*-system` namespaces) |
| istiod | 1 pod (`docker.io/istio/pilot:1.31.4`), 100m / 512Mi, no autoscaler. One pod means no PodDisruptionBudget, so it never blocks a node drain; the gateways keep serving while it restarts |
| Gateway | Deployment + Service `istio-system/istio-ingressgateway`, labels `app=istio-ingressgateway`, **`istio=ingressgateway`** (what OpenG2P Gateways select). 2 pods (`proxyv2:1.31.4`), spread over workers, PDB maxUnavailable 1, 100m / 128Mi, memory limit 1 Gi, no CPU limit |
| Service | **ClusterIP only** (since 2026-12-01, release revision 2): **80** → container 8080 (HTTP), 15021 (health `/healthz/ready`). Not reachable from outside the cluster: ATI's Traefik is the front door and forwards to port 80. Until 2026-12-01 it was NodePort 30080 / 30443 / 30521 (the openg2p-test layout, for an outside proxy) |
| Mesh settings (from OpenG2P's `operator.yaml`) | access logs to stdout, `pathNormalization: MERGE_SLASHES`, proxy idle timeout off, `holdApplicationUntilProxyStarts` |
| Left out vs OpenG2P / openg2p-test | tracing (no backend); gateway port 5432 (PostgreSQL is outside the cluster); the `istio-envoyfilter` SPDY filter (only needed when Rancher itself is served through this Istio) |

**OpenG2P Gateway objects listen on port 8080** (e.g. openg2p-test's `test/internal`, `commons/commons-keycloak`), so the
Service maps 80 → 8080, as in openg2p-test. Envoy opens 8080 only once a Gateway object exists, so with no Gateway
port 80 refuses connections; that is expected.

## What Istio is used for here, and what not

Istio is used **only as the HTTP router between ATI's Traefik and the apps** (north-south traffic):

```
user / phone → DNS <name>-oan.ati.gov.et → Traefik (LoadBalancer 10.1.165.53, HTTPS ends, ATI's certificate)
             → istio-ingressgateway:80 (ClusterIP) → app Service chosen by hostname/path
```

It is there because the OpenG2P and OAN charts publish their web routes only as Istio `Gateway` / `VirtualService`
objects (commons-base creates Keycloak's unconditionally; the registry charts have no Ingress templates).

**Not used:** no service mesh. No sidecar injection (no namespace is labelled `istio-injection` / `istio.io/rev`), no
mTLS (`PeerAuthentication`), no `AuthorizationPolicy` / `RequestAuthentication`, no `DestinationRule` / `EnvoyFilter`,
no tracing, no egress gateway. Service-to-service (east-west) traffic is plain Kubernetes Services (Calico /
kube-proxy) and never passes through Istio. istiod only configures the gateway pods. The `istio` / `istio-remote`
GatewayClasses under Gateway.Networking are created by istiod automatically and are unused.

## Verified

| Check | Result |
|---|---|
| `helm list -n istio-system` (plain Helm, 12:34 UTC) | `istio-base`, `istiod`, `istio-ingressgateway`: revision 1, `deployed`, chart 1.31.4; 15 Istio CRDs; no `HelmChart` objects left in kube-system |
| Pods | istiod on jzr2k; gateways on vzv98 and w65wj; all ready; gateway image injected as `proxyv2:1.31.4` |
| No sidecar injection | no namespace labelled `istio-injection` or `istio.io/rev` |
| Health `:30521/healthz/ready` | 200 on all 8 nodes (5 workers + 3 masters) |
| Routing (temporary Gateway + VirtualService `istio-smoke-test.invalid` → `db-proxy/haproxy-metrics:8404/healthz`, deleted afterwards) | **200** through `:30080` on all 5 workers; unknown host **404**; request in the gateway access log |
| **2026-12-01: switched to ClusterIP** (`install/istio.sh istio-ingressgateway`, server dry run first; revision 2, gateway pods not restarted) | Service `ClusterIP` 15021/80; ports 30080 / 30443 / 30521 closed on all 8 nodes; via the ClusterIP: health 200, same smoke test **200**, unknown host **404**; smoke objects deleted, no Gateway/VirtualService left |

## Operating it

`kubectl` / `helm` run on a control-plane node (e.g. 10.1.165.114): `sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml …`, `sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml …` (helm v3.22.1).

- **Use full resource names.** Traefik's CRDs include the Kubernetes Gateway API, so `kubectl get gateway` means
  `gateways.gateway.networking.k8s.io`, **not** Istio's. Use `gateways.networking.istio.io` and
  `virtualservices.networking.istio.io`.
- **Change a setting / upgrade:** edit `values/istio/<release>.yaml` (or `VERSION` in `install/istio.sh`) and run
  `install/istio.sh`. Upgrade order: base → istiod → gateway, one minor version at a time (Istio supports the control
  plane one minor ahead of the gateways, not behind). Rancher's Upgrade button also works, but then copy the change
  into `values/istio/` so the next scripted run doesn't undo it.
- **Gateway logs:** `kubectl -n istio-system logs -l app=istio-ingressgateway --tail=100`.
- **Never** label an app namespace `istio-injection=enabled`: that turns sidecars on for every pod in it.

## Certificate (HTTPS at Traefik)

HTTPS ends at Traefik with the certificate in Secret `istio-system/oan-tls` (the name: `ingress.tlsSecretName` in
[values/ati-platform.yaml](values/ati-platform.yaml)). The Secret is never in git or Helm: it is made from the
certificate and key files by [install/tls-secret.sh](install/tls-secret.sh), which streams them from the host that
holds them to a control-plane node and builds the Secret there in memory; nothing is printed but public details.

```
SRC="ssh <host with the files>" CERT=<cert file> KEY=<key file> CP="ssh <control-plane node>" install/tls-secret.sh
CHECK=1 ...      # checks only
```

It takes the files as delivered (Windows line endings, certificates in any order, root included), sends clients the
server certificate + intermediates in order, and stops unless: the key matches and has no passphrase, the certificate
is not expired, the chain verifies against public CAs, and it covers `keycloak.<domain>`. **Renewal = run it again**:
Traefik reloads the Secret by itself, no ati-platform upgrade. First time only: set `ingress.tlsSecretName` and run
`install/ati-platform.sh` (adds `tls:` to the Ingress).

**2026-12-02: ATI's `*.ati.gov.et` certificate installed for a trial** (ATI said it covers `*.oan.ati.gov.et`), with
`NAME_MISMATCH_OK=1`; ati-platform revision 6. Result, tested against 10.1.165.53:

| Request | Certificate served | Client result |
|---|---|---|
| `https://oan.ati.gov.et` (a name the certificate lists) | ATI's (CN `ati.gov.et`, Sectigo DV R36) | OK: the certificate and chain are installed correctly |
| `https://keycloak.oan.ati.gov.et`, `staff-portal.…` (every OAN host) | Traefik's own default (no installed certificate lists the name) | `curl: (60) self-signed certificate` |
| ATI's certificate forced for `keycloak.oan.ati.gov.et` | ATI's | `Verify return code: 62 (hostname mismatch)` |

A wildcard covers exactly one label (RFC 6125 §6.4.3; CA/Browser Forum rules): `*.ati.gov.et` covers
`oan.ati.gov.et`, not `keycloak.oan.ati.gov.et`. Check any certificate file with
`openssl x509 -in <file> -noout -checkhost keycloak.oan.ati.gov.et`. Needed: a certificate listing
**`*.oan.ati.gov.et`** (its own, or added to ATI's as an extra name); then run `install/tls-secret.sh` again with
the new files (no other change). Until then every OAN host behaves as before: Traefik's default certificate.

**2026-12-04: the OAN names became `<name>-oan.ati.gov.et`** ([HOSTS.md](HOSTS.md)), one label under `ati.gov.et`, so
this certificate covers them (`-checkhost keycloak-oan.ati.gov.et` matches): no new certificate needed. Takes effect
when the cluster is switched (HOSTS.md).

To remove the trial certificate: `tlsSecretName: ""`, `install/ati-platform.sh`, then delete Secret
`istio-system/oan-tls`.

## Open

| Item | Needs |
|---|---|
| Front door (agreed with ATI 2026-12-01): RKE2's Traefik, IngressClass `traefik`, Service `kube-system/rke2-traefik` LoadBalancer **10.1.165.53**. We add one Ingress (class `traefik`, host `*.<domain>`, namespace `istio-system`) → `istio-ingressgateway:80`, in the `ati-platform` chart | certificate: ATI's `*.ati.gov.et` (public CA, installed) covers the `<name>-oan.ati.gov.et` names (HOSTS.md); ATI: confirm 10.1.165.53 is fixed |
| The Istio Gateway for `*.<domain>` on 8080 (openg2p-test's `test/internal` equivalent), which every chart's `gateway:` values point at | in `ati-platform`, with the Ingress |
| DNS: the 20 `<name>-oan.ati.gov.et` names (HOSTS.md) → 10.1.165.53 in ATI's internal DNS (also used by the nodes, so pods resolve them), public DNS if phones/users outside need access | ATI |
| Traefik's settings (ATI's cluster config): entrypoint read timeout (Traefik 3 default 60 s, too short for large uploads), body size, forwarded headers | check with ATI |
