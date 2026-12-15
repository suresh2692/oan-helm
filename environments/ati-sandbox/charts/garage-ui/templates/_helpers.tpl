{{- define "garageUi.keep" -}}
helm.sh/resource-policy: keep
{{- end -}}

{{- /* The Keycloak client secret: read back from Secret <release namespace>/<name>; on the first install generated once
     per render and shared by every template that needs it (garage-ui.yaml, keycloak.yaml). */ -}}
{{- define "garageUi.clientSecret" -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace .Values.name -}}
{{- if and $existing $existing.data (hasKey $existing.data "oidc-client-secret") -}}
{{- index $existing.data "oidc-client-secret" | b64dec -}}
{{- else -}}
{{- if not (hasKey .Values "_clientSecret") }}{{ $_ := set .Values "_clientSecret" (randAlphaNum 40) }}{{ end -}}
{{- get .Values "_clientSecret" -}}
{{- end -}}
{{- end -}}

{{- /* Checks the values; renders nothing. Against a live cluster it also checks what this chart needs from outside it
     (the token Secret, Keycloak's admin Secret, the admin API Service and the Gateway from ati-platform), so a missing
     one stops the install before anything is applied. */ -}}
{{- define "garageUi.validate" -}}
{{- if not .Values.global.baseDomain }}{{ fail "global.baseDomain must be set (environments/ati/values/domain.yaml, passed first)" }}{{ end -}}
{{- range $what, $label := dict "host" .Values.host "s3Host" .Values.s3Host "oidc.keycloakHost" .Values.oidc.keycloakHost -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" (toString $label)) -}}
{{- fail (printf "%s %q: one DNS label (the address is <label>.<global.baseDomain>)" $what (toString $label)) -}}
{{- end -}}
{{- end -}}
{{- $roleUsed := false -}}
{{- range (.Values.accessControl.teams | default list) }}{{ if has $.Values.oidc.viewerRole (.claim_values | default list) }}{{ $roleUsed = true }}{{ end }}{{ end -}}
{{- if not $roleUsed -}}
{{- fail (printf "accessControl: no team has claim_values with the role %q (oidc.viewerRole), so nobody could use the UI" .Values.oidc.viewerRole) -}}
{{- end -}}
{{- if lookup "v1" "Namespace" "" "kube-system" -}}
{{- $a := .Values.admin -}}
{{- if not (lookup "v1" "Service" $a.namespace $a.service) -}}
{{- fail (printf "Service %s/%s (the Garage admin API) is missing: install ati-platform with garageAdmin.enabled first" $a.namespace $a.service) -}}
{{- end -}}
{{- $gw := .Values.ingress -}}
{{- if not (lookup "networking.istio.io/v1" "Gateway" $gw.namespace $gw.gatewayName) -}}
{{- fail (printf "Gateway %s/%s is missing: install ati-platform with ingress.enabled first" $gw.namespace $gw.gatewayName) -}}
{{- end -}}
{{- $tok := lookup "v1" "Secret" .Release.Namespace $a.tokenSecret -}}
{{- if not (and $tok $tok.data (hasKey $tok.data "token")) -}}
{{- fail (printf "Secret %s/%s (key token) is missing: make it with install/garage-ui-token.sh" .Release.Namespace $a.tokenSecret) -}}
{{- end -}}
{{- if .Values.oidc.setup.enabled -}}
{{- $s := .Values.oidc.setup -}}
{{- $adm := lookup "v1" "Secret" $s.namespace $s.adminSecret -}}
{{- if not (and $adm $adm.data (hasKey $adm.data $s.adminSecretKey)) -}}
{{- fail (printf "Secret %s/%s (key %s, Keycloak's admin password) is missing: install Commons first" $s.namespace $s.adminSecret $s.adminSecretKey) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
