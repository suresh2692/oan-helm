# ATI platform

Platform glue for ATI's `oan-cluster`: Services for the PostgreSQL and Garage VMs, the HAProxy proxy in front of them
(PostgreSQL traffic goes to `proxy.postgres.port` / `proxy.commonsDb.port` on the chosen VM: 6432 = PgBouncer there),
the Commons names the OpenG2P charts expect, the private-ECR pull-secret refresher, the web entry (Istio Gateway +
Traefik Ingress for `*.<baseDomain>`), the PostgreSQL router `db-proxy/db-router` (PgBouncer: one name for databases on
the registry and Commons servers; every setting is under `dbRouter` in the values, and each server's admin password must
be in a Secret in `db-proxy`, made by `install/db-admin-secret.sh`) and the Roles commons-services needs in the registry
namespaces.

**Release `ati-platform`, namespace `infra`.** Values: `environments/ati/values/domain.yaml` followed by
`environments/ati/values/ati-platform.yaml` in the `suresh2692/oan-helm` repository, branch `ati-onprem`. The chart's
own defaults install nothing useful.

- **Upgrade** keeps the release's current values: picking a newer chart version works as is.
- Prefer Upgrade to uninstall + install. Every object is kept on uninstall; a new install takes them over only under
  the same release name (`ati-platform`, namespace `infra`), and only with the values above pasted into Edit YAML:
  the chart's own defaults install nothing useful.
- To change the domain, change it in every release (RANCHER.md, "Changing the domain"), not only here.
- A value changed here is not in git: copy it back to the values file, or the next scripted install reverts it.
