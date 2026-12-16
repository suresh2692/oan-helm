{{- define "landApi.keep" -}}
helm.sh/resource-policy: keep
{{- end -}}

{{- define "landApi.labels" -}}
app.kubernetes.io/name: land-api
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{- /* The generated values, as the Secret's keys: read back from Secret <release namespace>/<secretName> when it has
     them; otherwise generated once per render and cached in .Values._landApi, so the Secret and the setup Job get the
     same ones. Renders nothing: read .Values._landApi after including it. */ -}}
{{- define "landApi.gen" -}}
{{- if not (hasKey .Values "_landApi") -}}
{{- $old := (lookup "v1" "Secret" .Release.Namespace .Values.secretName).data | default dict -}}
{{- $g := dict -}}
{{- range $key, $kind := dict "POSTGRES_PASSWORD" "random" "LAND_SVC_ODOO_PGPASSWORD" "random" "LAND_SVC_LOOKUP_API_KEY" "random" "LAND_SVC_KEYCLOAK_CLIENT_SECRET" "random" "LAND_SVC_PARTNER_SIGNING_PRIVATE_KEY_PEM" "rsa" -}}
{{- if hasKey $old $key -}}
{{- $_ := set $g $key (index $old $key | b64dec) -}}
{{- else if eq $kind "rsa" -}}
{{- $_ := set $g $key (genPrivateKey "rsa") -}}
{{- else -}}
{{- $_ := set $g $key (randAlphaNum 40) -}}
{{- end -}}
{{- end -}}
{{- $_ := set .Values "_landApi" $g -}}
{{- end -}}
{{- end -}}

{{- /* The connection settings and names the service and the setup Job share (Secret keys = the service's environment
     variable names), from the values above. Needs landApi.gen first (the key id comes from the signing key). */ -}}
{{- define "landApi.settings" -}}
{{- $v := .Values -}}
{{- $pem := index .Values "_landApi" "LAND_SVC_PARTNER_SIGNING_PRIVATE_KEY_PEM" -}}
LAND_SVC_CONTROL_PGHOST: {{ $v.controlDb.host | quote }}
LAND_SVC_CONTROL_PGPORT: {{ $v.controlDb.port | quote }}
LAND_SVC_CONTROL_PGDATABASE: {{ $v.controlDb.database | quote }}
LAND_SVC_CONTROL_PGUSER: {{ $v.controlDb.user | quote }}
LAND_SVC_CONTROL_AUTO_CREATE: "false"
LAND_SVC_ODOO_PGHOST: {{ $v.registryDb.readHost | quote }}
LAND_SVC_ODOO_PGPORT: {{ $v.registryDb.readPort | quote }}
LAND_SVC_ODOO_PGDATABASE: {{ $v.registryDb.database | quote }}
LAND_SVC_ODOO_PGUSER: {{ $v.registryDb.user | quote }}
LAND_SVC_KEYCLOAK_TOKEN_URL: {{ printf "%s/realms/%s/protocol/openid-connect/token" (trimSuffix "/" $v.keycloak.url) $v.keycloak.realm | quote }}
LAND_SVC_KEYCLOAK_CLIENT_ID: {{ $v.keycloak.clientId | quote }}
LAND_SVC_PARTNER_SENDER_ID: {{ $v.partner.id | quote }}
LAND_SVC_PARTNER_SIGNING_KID: {{ printf "%s-%s" $v.partner.kidPrefix (sha256sum $pem | trunc 12) | quote }}
{{- end -}}

{{- /* The Service behind a host value "<name>.<namespace>.svc...", as <namespace>/<name>; empty for any other host. */ -}}
{{- define "landApi.svcOf" -}}
{{- $p := splitList "." . -}}
{{- if and (ge (len $p) 3) (eq (index $p 2) "svc") }}{{ index $p 1 }}/{{ index $p 0 }}{{ end -}}
{{- end -}}

{{- /* Checks the values; renders nothing. Against a live cluster it also checks what this chart needs from outside it
     (pull secret, admin Secrets, database Services, Gateway), so a missing one stops the install before anything is
     applied. */ -}}
{{- define "landApi.validate" -}}
{{- $sub := index .Values "oan-land-api-integration" -}}
{{- if ne $sub.existingSecret .Values.secretName -}}
{{- fail (printf "oan-land-api-integration.existingSecret (%s) must equal secretName (%s): the service reads the Secret this chart makes" $sub.existingSecret .Values.secretName) -}}
{{- end -}}
{{- if $sub.postgres.enabled -}}
{{- fail "oan-land-api-integration.postgres.enabled must be false: the database is on service-db (controlDb)" -}}
{{- end -}}
{{- if $sub.virtualService.enabled -}}
{{- fail "oan-land-api-integration.virtualService.enabled must be false: this chart's route (values route) is the one on ATI's Gateway" -}}
{{- end -}}
{{- if .Values.route.enabled -}}
{{- if not .Values.global.baseDomain }}{{ fail "global.baseDomain must be set (environments/ati/values/domain.yaml, passed first)" }}{{ end -}}
{{- $label := printf "%s%s" .Values.route.host (.Values.global.hostSuffix | default "") -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" $label) -}}
{{- fail (printf "route.host + global.hostSuffix %q: one DNS label (the address is <label>.<global.baseDomain>)" $label) -}}
{{- end -}}
{{- if not .Values.route.paths -}}
{{- fail "route.paths: list the path prefixes to publish (/v1/lookups); an empty list would publish the dashboard, which has no login" -}}
{{- end -}}
{{- end -}}
{{- if lookup "v1" "Namespace" "" "kube-system" -}}
{{- $ns := .Release.Namespace -}}
{{- range ($sub.imagePullSecrets | default list) -}}
{{- if not (lookup "v1" "Secret" $ns .name) -}}
{{- fail (printf "pull secret %s/%s is missing: add %s to ecr.namespaces in values/ati-platform.yaml and upgrade ati-platform" $ns .name $ns) -}}
{{- end -}}
{{- end -}}
{{- if .Values.setup.enabled -}}
{{- range list .Values.controlDb .Values.registryDb .Values.keycloak (dict "adminSecret" .Values.partner.pmSecret "adminSecretKey" .Values.partner.pmSecretKey) -}}
{{- $s := lookup "v1" "Secret" $ns .adminSecret -}}
{{- if not (and $s $s.data (hasKey $s.data .adminSecretKey)) -}}
{{- fail (printf "Secret %s/%s (key %s) is missing: run install/land-api-secrets.sh (LAND-API.md, before the install)" $ns .adminSecret .adminSecretKey) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range list .Values.controlDb.host .Values.registryDb.readHost .Values.registryDb.adminHost -}}
{{- $svc := include "landApi.svcOf" . -}}
{{- if and $svc (not (lookup "v1" "Service" (dir $svc) (base $svc))) -}}
{{- fail (printf "Service %s (host %s) is missing: install ati-platform with its db-proxy first" $svc .) -}}
{{- end -}}
{{- end -}}
{{- if .Values.route.enabled -}}
{{- if not (lookup "networking.istio.io/v1" "Gateway" .Values.route.gatewayNamespace .Values.route.gatewayName) -}}
{{- fail (printf "Gateway %s/%s is missing: install ati-platform with ingress.enabled first" .Values.route.gatewayNamespace .Values.route.gatewayName) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
