{{/*
Values the chart generates for its Secrets. secret.yaml is rendered twice in
one install: once as the Secret and once for the hub's checksum/secret
annotation. Each value is made once and cached on the root context, so both
renders use the same one and the checksum matches the Secret. Otherwise the
next upgrade would correct the checksum and restart the hub for nothing.
*/}}

{{/*
Cookie password: hub.cookiePassword, else the one the chart's Secret already
holds, else a new random one. Reusing the stored value matters: a new cookie
password signs everyone out. lookup returns nothing when the chart is
rendered without cluster access (helm template, Argo CD), so those installs
get a new value on every render and must set hub.cookiePassword or
hub.cookiePasswordExistingSecret. Empty when hub.cookiePasswordExistingSecret
is set.
*/}}
{{- define "radar-hub.cookiePassword" -}}
{{- if not (hasKey . "cookiePasswordCache") -}}
{{- $value := .Values.hub.cookiePassword -}}
{{- if and (not $value) (not .Values.hub.cookiePasswordExistingSecret) -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (include "radar-hub.secretName" .) -}}
{{- if and $existing $existing.data (hasKey $existing.data "cookie-password") -}}
{{- $value = index $existing.data "cookie-password" | b64dec -}}
{{- else -}}
{{- $value = randAlphaNum 48 -}}
{{- end -}}
{{- end -}}
{{- $_ := set . "cookiePasswordCache" ($value | toString) -}}
{{- end -}}
{{- get . "cookiePasswordCache" -}}
{{- end }}

{{/*
OIDC client secret for auth.oidc.clientSecretGenerate: the one the generated
Secret already holds, else a new random one. A new value would no longer
match the one registered with the identity provider, and SSO sign-in would
fail. lookup returns nothing when the chart is rendered without cluster
access, so those installs would get a new value on every render; set
auth.oidc.clientSecret or clientSecretExistingSecret there.
*/}}
{{- define "radar-hub.generatedOIDCClientSecret" -}}
{{- if not (hasKey . "oidcClientSecretCache") -}}
{{- $value := "" -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (include "radar-hub.oidcClientSecretName" .) -}}
{{- if and $existing $existing.data (hasKey $existing.data "client-secret") -}}
{{- $value = index $existing.data "client-secret" | b64dec -}}
{{- else -}}
{{- $value = randAlphaNum 48 -}}
{{- end -}}
{{- $_ := set . "oidcClientSecretCache" $value -}}
{{- end -}}
{{- get . "oidcClientSecretCache" -}}
{{- end }}
