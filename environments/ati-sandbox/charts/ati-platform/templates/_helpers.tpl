{{- define "ati.keep" -}}
helm.sh/resource-policy: keep
{{- end -}}

{{- /* Checks the proxy values; renders nothing. Every VM HAProxy sends PostgreSQL traffic to must exist in vms and
     list the port HAProxy uses (its infra Service only forwards the listed ports). Skipped while vms is empty (the
     chart's own defaults). */ -}}
{{- define "ati.proxy.validate" -}}
{{- $p := .Values.proxy -}}
{{- if .Values.vms -}}
{{- $vms := dict -}}
{{- range .Values.vms }}{{ $_ := set $vms .name . }}{{ end -}}
{{- $uses := list (list "proxy.postgres" $p.postgres.primary $p.postgres.port) (list "proxy.postgres" $p.postgres.replica $p.postgres.port) -}}
{{- if $p.commonsDb.enabled -}}
{{- $uses = append $uses (list "proxy.commonsDb" $p.commonsDb.server $p.commonsDb.port) -}}
{{- if $p.commonsDb.replica }}{{ $uses = append $uses (list "proxy.commonsDb" $p.commonsDb.replica $p.commonsDb.port) }}{{ end -}}
{{- end -}}
{{- range $p.servers -}}
{{- $uses = append $uses (list (printf "proxy.servers %s" .name) .server .port) -}}
{{- if .replica }}{{ $uses = append $uses (list (printf "proxy.servers %s" .name) .replica .port) }}{{ end -}}
{{- end -}}
{{- range $uses -}}
{{- $what := index . 0 }}{{ $name := index . 1 }}{{ $port := index . 2 -}}
{{- if not (hasKey $vms $name) }}{{ fail (printf "%s: VM %q is not in vms" $what $name) }}{{ end -}}
{{- $found := false -}}
{{- range (get $vms $name).ports }}{{ if eq (int .port) (int $port) }}{{ $found = true }}{{ end }}{{ end -}}
{{- if not $found }}{{ fail (printf "%s.port %v: VM %s does not list that port in vms[].ports" $what $port $name) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- /* proxy.servers: names and HAProxy ports must not clash with each other or with the fixed ones */ -}}
{{- $names := list "registry-db" "registry-db-read" "commons-db" "garage" "haproxy-metrics" "db-router" -}}
{{- $ports := list 5432 5433 3900 9000 8404 -}}
{{- if $p.commonsDb.enabled }}{{ $ports = concat $ports (list (int $p.commonsDb.rwPort) (int $p.commonsDb.roPort)) }}{{ end -}}
{{- range $p.servers -}}
{{- if not (regexMatch "^[a-z]([a-z0-9-]{0,40}[a-z0-9])?$" (toString .name)) -}}
{{- fail (printf "proxy.servers: name %q: lower-case letters, digits and - only" (toString .name)) -}}
{{- end -}}
{{- if has .name $names }}{{ fail (printf "proxy.servers: name %q is taken (another Service in the proxy namespace)" .name) }}{{ end -}}
{{- $names = append $names .name -}}
{{- if not (and .server .port .rwPort .roPort) }}{{ fail (printf "proxy.servers %s needs server, port, rwPort and roPort" .name) }}{{ end -}}
{{- range list .rwPort .roPort -}}
{{- if has (int .) $ports }}{{ fail (printf "proxy.servers: HAProxy port %v is used twice (or is a fixed one)" .) }}{{ end -}}
{{- $ports = append $ports (int .) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- /* One PgBouncer setting value: numbers without exponent, booleans as 1/0, single quotes around text with spaces
     (the [databases] connection strings need that). */ -}}
{{- define "ati.dbRouter.value" -}}
{{- if kindIs "float64" . -}}{{ int64 . }}
{{- else if kindIs "bool" . -}}{{ ternary "1" "0" . }}
{{- else if contains " " (toString .) -}}'{{ . }}'
{{- else -}}{{ . }}
{{- end -}}
{{- end -}}

{{- /* The server of one dbRouter.databases entry (short form: the value; long form: its `server`). */ -}}
{{- define "ati.dbRouter.serverOf" -}}
{{- if kindIs "map" . -}}{{ get . "server" | toString }}{{- else -}}{{ toString . }}{{- end -}}
{{- end -}}

{{- /* Checks the dbRouter values; renders nothing. */ -}}
{{- define "ati.dbRouter.validate" -}}
{{- $r := .Values.dbRouter -}}
{{- if not (regexMatch "^[a-z_][a-z0-9_]*$" $r.auth.user) -}}
{{- fail (printf "dbRouter.auth.user %q: lower-case letters, digits and _ only" $r.auth.user) -}}
{{- end -}}
{{- range $name, $s := $r.servers -}}
{{- if not (regexMatch "^[a-z][a-z0-9_]*$" $name) -}}
{{- fail (printf "dbRouter.servers: name %q: lower-case letters, digits and _ only" $name) -}}
{{- end -}}
{{- if not (and $s.host $s.port) -}}
{{- fail (printf "dbRouter.servers.%s needs host and port" $name) -}}
{{- end -}}
{{- if and $r.setup.enabled (not $s.adminSecret) -}}
{{- fail (printf "dbRouter.servers.%s needs adminSecret (its postgres password, for the setup Job)" $name) -}}
{{- end -}}
{{- end -}}
{{- range $db, $d := $r.databases -}}
{{- if not (regexMatch "^[A-Za-z0-9_]+$" $db) -}}
{{- fail (printf "dbRouter.databases: name %q: letters, digits and _ only" $db) -}}
{{- end -}}
{{- $server := include "ati.dbRouter.serverOf" $d -}}
{{- if not (hasKey $r.servers $server) -}}
{{- fail (printf "dbRouter.databases.%s names server %q, which is not in dbRouter.servers" $db $server) -}}
{{- end -}}
{{- if kindIs "map" $d -}}
{{- range $k := list "host" "port" "auth_user" "auth_dbname" "user" "password" -}}
{{- if hasKey $d $k -}}
{{- fail (printf "dbRouter.databases.%s.%s is set by the chart (from its server)" $db $k) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $k := list "listen_addr" "listen_port" "unix_socket_dir" "auth_type" "auth_file" "auth_query" "auth_user" "auth_dbname" -}}
{{- if hasKey $r.pgbouncer $k -}}
{{- fail (printf "dbRouter.pgbouncer.%s is set by the chart" $k) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- /* Checks garageAdmin (the Garage admin API Service for the garage-ui chart); renders nothing. */ -}}
{{- define "ati.garageAdmin.validate" -}}
{{- $a := .Values.garageAdmin -}}
{{- if not $a.vms }}{{ fail "garageAdmin.vms: list the Garage VMs (names from vms) behind the admin API Service" }}{{ end -}}
{{- $vms := dict -}}
{{- range .Values.vms }}{{ $_ := set $vms .name . }}{{ end -}}
{{- range $a.vms -}}
{{- if not (hasKey $vms .) }}{{ fail (printf "garageAdmin.vms: VM %q is not in vms" .) }}{{ end -}}
{{- $found := false -}}
{{- range (get $vms .).ports }}{{ if eq (int .port) (int $a.port) }}{{ $found = true }}{{ end }}{{ end -}}
{{- if not $found }}{{ fail (printf "garageAdmin.vms: VM %s does not list port %v in vms[].ports" . $a.port) }}{{ end -}}
{{- end -}}
{{- end -}}
