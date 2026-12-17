{{- /* Named "atiNidp.*": template names are shared with the subchart, whose own are "nidp.*". */ -}}

{{- define "atiNidp.keep" -}}
helm.sh/resource-policy: keep
{{- end -}}

{{- define "atiNidp.labels" -}}
app.kubernetes.io/name: nidp
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{- define "atiNidp.true" -}}
{{- if eq (toString .) "true" }}true{{ end -}}
{{- end -}}

{{- /* The generated values, as the Secret's keys: read back from Secret <release namespace>/<secretName> when it has
     them; otherwise generated once per render and cached in .Values._nidp, so the Secret and the setup Job get the
     same ones. FARMER_DEDUP_GEN2_DB_PASSWORD is not one of the service's settings (it reads the whole address,
     FARMER_DEDUP_GEN2_DB_DATASOURCE); it is kept so the address stays the same. Renders nothing: read .Values._nidp
     after including it. */ -}}
{{- define "atiNidp.gen" -}}
{{- if not (hasKey .Values "_nidp") -}}
{{- $old := (lookup "v1" "Secret" .Release.Namespace .Values.secretName).data | default dict -}}
{{- $g := dict -}}
{{- range $key, $kind := dict "FARMER_DEDUP_SERVICE_DB_PASSWORD" "random" "FARMER_DEDUP_GEN2_DB_PASSWORD" "random" "FARMER_DEDUP_GEN2_SIGNING_KEY_PEM" "rsa" -}}
{{- if hasKey $old $key -}}
{{- $_ := set $g $key (index $old $key | b64dec) -}}
{{- else if eq $kind "rsa" -}}
{{- $_ := set $g $key (genPrivateKey "rsa") -}}
{{- else -}}
{{- $_ := set $g $key (randAlphaNum 40) -}}
{{- end -}}
{{- end -}}
{{- $_ := set .Values "_nidp" $g -}}
{{- end -}}
{{- end -}}

{{- /* The settings the service and the setup Job share (Secret keys = the service's environment variable names), from
     the values above. Needs atiNidp.gen first (the key id comes from the signing key, the registry address holds the
     generated password). */ -}}
{{- define "atiNidp.settings" -}}
{{- $v := .Values -}}
{{- $g := index .Values "_nidp" -}}
FARMER_DEDUP_SERVICE_DB_DRIVER: postgresql+asyncpg
FARMER_DEDUP_SERVICE_DB_HOSTNAME: {{ $v.serviceDb.host | quote }}
FARMER_DEDUP_SERVICE_DB_PORT: {{ $v.serviceDb.port | quote }}
FARMER_DEDUP_SERVICE_DB_NAME: {{ $v.serviceDb.database | quote }}
FARMER_DEDUP_SERVICE_DB_USERNAME: {{ $v.serviceDb.user | quote }}
FARMER_DEDUP_SERVICE_DB_AUTO_MIGRATE: "true"
FARMER_DEDUP_GEN2_PARTNER_ID: {{ $v.gen2.partner.id | quote }}
FARMER_DEDUP_GEN2_SIGNING_KEY_ID: {{ printf "%s-%s" $v.gen2.partner.kidPrefix (sha256sum (index $g "FARMER_DEDUP_GEN2_SIGNING_KEY_PEM") | trunc 12) | quote }}
{{- if $v.gen2.accounts }}
{{- $r := $v.gen2.registryDb }}
FARMER_DEDUP_GEN2_DB_DATASOURCE: {{ printf "postgresql+asyncpg://%s:%s@%s:%v/%s" $r.user (index $g "FARMER_DEDUP_GEN2_DB_PASSWORD") $r.host $r.port $r.database | quote }}
{{- end }}
{{- end -}}

{{- /* The Service behind a host value "<name>.<namespace>.svc...", as <namespace>/<name>; empty for any other host. */ -}}
{{- define "atiNidp.svcOf" -}}
{{- $p := splitList "." . -}}
{{- if and (ge (len $p) 3) (eq (index $p 2) "svc") }}{{ index $p 1 }}/{{ index $p 0 }}{{ end -}}
{{- end -}}

{{- /* Checks the values; renders nothing. Against a live cluster it also checks what this chart needs from outside it
     (pull secret, admin Secrets, database Services), so a missing one stops the install before anything is
     applied. */ -}}
{{- define "atiNidp.validate" -}}
{{- $sub := index .Values "oan-nidp-integration" -}}
{{- $env := $sub.env | default dict -}}
{{- if ne $sub.existingSecret .Values.secretName -}}
{{- fail (printf "oan-nidp-integration.existingSecret (%s) must equal secretName (%s): the service reads the Secret this chart makes" $sub.existingSecret .Values.secretName) -}}
{{- end -}}
{{- if $sub.postgres.enabled -}}
{{- fail "oan-nidp-integration.postgres.enabled must be false: the database is on service-db (serviceDb)" -}}
{{- end -}}
{{- if $sub.ecrPullSecret.enabled -}}
{{- fail "oan-nidp-integration.ecrPullSecret.enabled must be false: ATI's nodes have no AWS role; the image is pulled with ecr-creds (imagePullSecrets)" -}}
{{- end -}}
{{- /* the Secret's keys (atiNidp.settings, atiNidp.gen), plus the address that would override the service database's parts */ -}}
{{- range $key := list "FARMER_DEDUP_SERVICE_DB_DRIVER" "FARMER_DEDUP_SERVICE_DB_HOSTNAME" "FARMER_DEDUP_SERVICE_DB_PORT" "FARMER_DEDUP_SERVICE_DB_NAME" "FARMER_DEDUP_SERVICE_DB_USERNAME" "FARMER_DEDUP_SERVICE_DB_PASSWORD" "FARMER_DEDUP_SERVICE_DB_AUTO_MIGRATE" "FARMER_DEDUP_SERVICE_DB_DATASOURCE" "FARMER_DEDUP_GEN2_PARTNER_ID" "FARMER_DEDUP_GEN2_SIGNING_KEY_ID" "FARMER_DEDUP_GEN2_SIGNING_KEY_PEM" "FARMER_DEDUP_GEN2_DB_DATASOURCE" -}}
{{- if hasKey $env $key -}}
{{- fail (printf "oan-nidp-integration.env.%s: set by this chart (values serviceDb / gen2), not in env" $key) -}}
{{- end -}}
{{- end -}}
{{- if include "atiNidp.true" (index $env "FARMER_DEDUP_MOCK_NIDP_ENABLED" | default "") -}}
{{- fail "oan-nidp-integration.env.FARMER_DEDUP_MOCK_NIDP_ENABLED: the built-in mock answers PROCESSED with made-up names for any ID, and the service writes what it is told; never on ATI" -}}
{{- end -}}
{{- if include "atiNidp.true" (index $env "FARMER_DEDUP_GEN2_AUTO_APPROVE" | default "") -}}
{{- fail "oan-nidp-integration.env.FARMER_DEDUP_GEN2_AUTO_APPROVE: needs an AWE client this chart does not make; the registry's approvers approve the change requests" -}}
{{- end -}}
{{- if include "atiNidp.true" (index $env "FARMER_DEDUP_GEN2_BACKGROUND_ENABLED" | default "") -}}
{{- if not .Values.gen2.accounts -}}
{{- fail "oan-nidp-integration.env.FARMER_DEDUP_GEN2_BACKGROUND_ENABLED needs gen2.accounts: true (the registry login and the partner)" -}}
{{- end -}}
{{- $url := index $env "FARMER_DEDUP_NIDP_GET_DATA_BY_ID_URL" | default "" | toString -}}
{{- if or (not $url) (contains "localhost" $url) -}}
{{- fail "oan-nidp-integration.env.FARMER_DEDUP_GEN2_BACKGROUND_ENABLED needs FARMER_DEDUP_NIDP_GET_DATA_BY_ID_URL (NIDP's getDataById address, from ATI)" -}}
{{- end -}}
{{- end -}}
{{- if lookup "v1" "Namespace" "" "kube-system" -}}
{{- $ns := .Release.Namespace -}}
{{- range ($sub.imagePullSecrets | default list) -}}
{{- if not (lookup "v1" "Secret" $ns .name) -}}
{{- fail (printf "pull secret %s/%s is missing: add %s to ecr.namespaces in values/ati-platform.yaml and upgrade ati-platform" $ns .name $ns) -}}
{{- end -}}
{{- end -}}
{{- $needed := list .Values.serviceDb -}}
{{- $hosts := list .Values.serviceDb.host -}}
{{- if .Values.gen2.accounts -}}
{{- $needed = concat $needed (list .Values.gen2.registryDb (dict "adminSecret" .Values.gen2.partner.pmSecret "adminSecretKey" .Values.gen2.partner.pmSecretKey)) -}}
{{- $hosts = append $hosts .Values.gen2.registryDb.host -}}
{{- end -}}
{{- if .Values.setup.enabled -}}
{{- range $needed -}}
{{- $s := lookup "v1" "Secret" $ns .adminSecret -}}
{{- if not (and $s $s.data (hasKey $s.data .adminSecretKey)) -}}
{{- fail (printf "Secret %s/%s (key %s) is missing: run install/land-api-secrets.sh (NIDP.md, before the install)" $ns .adminSecret .adminSecretKey) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $hosts -}}
{{- $svc := include "atiNidp.svcOf" . -}}
{{- if and $svc (not (lookup "v1" "Service" (dir $svc) (base $svc))) -}}
{{- fail (printf "Service %s (host %s) is missing: install ati-platform with its db-proxy first" $svc .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
