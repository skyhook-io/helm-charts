{{/*
Expand the name of the chart.
*/}}
{{- define "radar-hub.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name. <release>-radar-hub unless overridden.
*/}}
{{- define "radar-hub.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "radar-hub.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "radar-hub.labels" -}}
helm.sh/chart: {{ include "radar-hub.chart" . }}
{{ include "radar-hub.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "radar-hub.selectorLabels" -}}
app.kubernetes.io/name: {{ include "radar-hub.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "radar-hub.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "radar-hub.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Component-specific names.
*/}}
{{- define "radar-hub.hubName" -}}
{{- printf "%s-hub" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "radar-hub.webName" -}}
{{- printf "%s-web" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "radar-hub.secretName" -}}
{{- printf "%s-config" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Image tags default to the chart appVersion when not pinned.
*/}}
{{- define "radar-hub.hubImage" -}}
{{- $tag := default .Chart.AppVersion .Values.image.hub.tag -}}
{{- printf "%s:%s" .Values.image.hub.repository $tag -}}
{{- end }}

{{- define "radar-hub.webImage" -}}
{{- $tag := default .Chart.AppVersion .Values.image.web.tag -}}
{{- printf "%s:%s" .Values.image.web.repository $tag -}}
{{- end }}

{{/*
Name of the bundled (eval) Postgres — its Secret, headless Service, and
StatefulSet all share this name.
*/}}
{{- define "radar-hub.bundledPostgresName" -}}
{{- printf "%s-postgres" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Postgres DSN source resolution. Returns the secretName + key the hub
Deployment (main container + migrate initContainer) pulls HUB_DB_DSN from.
Kept in one place so both stay in sync.

Resolution (exactly one is valid — enforced by the guard in secret.yaml):
  1. bundled.enabled           → chart-managed bundled Secret, key "dsn"
  2. external.existingSecret   → that Secret, key = external.secretKey | "dsn"
  3. external.cnpgCluster      → "<cluster>-app" (CNPG default), key = external.secretKey | "uri"
*/}}
{{- define "radar-hub.postgresSecretRef" -}}
{{- if .Values.postgres.bundled.enabled -}}
name: {{ include "radar-hub.bundledPostgresName" . | quote }}
key: dsn
{{- else if .Values.postgres.external.existingSecret -}}
name: {{ .Values.postgres.external.existingSecret | quote }}
key: {{ .Values.postgres.external.secretKey | default "dsn" | quote }}
{{- else if .Values.postgres.external.cnpgCluster -}}
name: {{ printf "%s-app" .Values.postgres.external.cnpgCluster | quote }}
key: {{ .Values.postgres.external.secretKey | default "uri" | quote }}
{{- end -}}
{{- end }}

{{/*
The sandbox runs the hub's own turn worker and sidecar, so it follows the hub's
tag: pinning image.hub.tag alone must not leave the sandbox on appVersion.
*/}}
{{- define "radar-hub.agentSandboxImage" -}}
{{- $tag := default (default .Chart.AppVersion .Values.image.hub.tag) .Values.image.agentSandbox.tag -}}
{{- printf "%s:%s" .Values.image.agentSandbox.repository $tag -}}
{{- end }}

{{/*
Namespace the per-turn AI agent Jobs run in. Release-scoped by default so two
installs in one cluster get separate sandboxes and neither adopts a namespace
that happens to already exist under a generic name.
*/}}
{{- define "radar-hub.agentNamespace" -}}
{{- default (printf "%s-sandbox" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-") .Values.hub.agent.sandbox.namespace }}
{{- end }}

{{- define "radar-hub.agentSecretName" -}}
{{- default (printf "%s-agent" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-") .Values.hub.agent.credentials.existingSecret }}
{{- end }}

{{/*
Hub URL as resolved from OUTSIDE the release namespace. HUB_SELF_URL is the
back-channel the sandbox pod dials for the MCP tunnel, so unlike publicURL it
must be an in-cluster FQDN, and unlike the bundled Postgres DSN it cannot be a
bare Service name. It never carries radar-hub.basePath: the hub adds that
itself.
*/}}
{{- define "radar-hub.hubSelfURL" -}}
{{- printf "http://%s.%s.svc.%s:%d" (include "radar-hub.hubName" .) .Release.Namespace .Values.clusterDomain (int .Values.service.hub.port) -}}
{{- end }}

{{/*
Key the model credential is written under, inside the sandbox Secret. Named by
provider (jobengine/launcher.go), so flipping hub.agent.provider moves the
key rather than needing a second Secret — and the unselected provider's key
never exists in the cluster.
*/}}
{{- define "radar-hub.agentKeyName" -}}
{{- if eq .Values.hub.agent.provider "anthropic" -}}
HUB_AGENT_ANTHROPIC_API_KEY
{{- else if eq .Values.hub.agent.provider "vertex" -}}
HUB_AGENT_VERTEX_CREDENTIALS
{{- else if eq .Values.hub.agent.provider "openai-compatible" -}}
HUB_AGENT_OPENAI_COMPAT_API_KEY
{{- else -}}
HUB_AGENT_BEDROCK_API_KEY
{{- end -}}
{{- end }}

{{/*
DSN the SANDBOX POD resolves. Explicit value wins. Otherwise derived for the
bundled eval Postgres, whose own `dsn` key is a bare Service name and therefore
unresolvable from another namespace.

The bundled password is deliberately NOT re-derived here: postgres-bundled.yaml
generates one with randAlphaNum when it cannot look up the existing Secret, and
a second generate call would produce a different string. The guard in
secret.yaml requires an explicit postgres.bundled.auth.password before this
path is reachable.
*/}}
{{- define "radar-hub.agentPodDSN" -}}
{{- if .Values.hub.agent.credentials.podDSN -}}
{{- .Values.hub.agent.credentials.podDSN -}}
{{- else -}}
{{- $auth := .Values.postgres.bundled.auth -}}
{{- $host := printf "%s.%s.svc.%s" (include "radar-hub.bundledPostgresName" .) .Release.Namespace .Values.clusterDomain -}}
{{- /* Match postgres-bundled.yaml: URI components, not form encoding. */ -}}
{{- $u := $auth.username | urlquery | replace "+" "%20" -}}
{{- $p := $auth.password | urlquery | replace "+" "%20" -}}
{{- $d := $auth.database | urlquery | replace "+" "%20" -}}
{{- printf "postgres://%s:%s@%s:5432/%s?sslmode=disable" $u $p $host $d -}}
{{- end -}}
{{- end }}

{{/*
Host and port of hub.publicURL, split from urlParse's host:port. A bracketed
IPv6 host keeps its brackets. The port falls back to the scheme default.
*/}}
{{- define "radar-hub.publicURLHost" -}}
{{- $hostport := (urlParse .Values.hub.publicURL).host -}}
{{- if hasPrefix "[" $hostport -}}
{{- regexFind "^\\[[^\\]]*\\]" $hostport | lower -}}
{{- else -}}
{{- regexReplaceAll ":[0-9]*$" $hostport "" | trimSuffix "." | lower -}}
{{- end -}}
{{- end }}

{{- define "radar-hub.publicURLPort" -}}
{{- $hostport := (urlParse .Values.hub.publicURL).host -}}
{{- $port := regexFind "[0-9]+$" (regexFind ":[0-9]+$" (regexReplaceAll "^\\[[^\\]]*\\]" $hostport "")) -}}
{{- if $port -}}
{{- $port -}}
{{- else if eq (urlParse .Values.hub.publicURL).scheme "http" -}}
80
{{- else -}}
443
{{- end -}}
{{- end }}

{{/*
The path the hub is served under: the path part of hub.publicURL without a
trailing slash. "/hub" for https://example.com/hub, "" for a URL with no path.
The hub and the web image apply the same rule, so every URL and route in this
chart that carries the path takes it from here.
*/}}
{{- define "radar-hub.basePath" -}}
{{- $u := urlParse .Values.hub.publicURL -}}
{{- if $u.host -}}
{{- regexReplaceAll "/+$" $u.path "" -}}
{{- end -}}
{{- end }}

{{/*
hub.publicURL as the hub reads it. With a path it is scheme://host plus
radar-hub.basePath, so nothing appended to it starts with "//". With no path
it is the value as written.
*/}}
{{- define "radar-hub.publicURLNormalized" -}}
{{- $basePath := include "radar-hub.basePath" . -}}
{{- if $basePath -}}
{{- $u := urlParse .Values.hub.publicURL -}}
{{- printf "%s://%s%s" $u.scheme $u.host $basePath -}}
{{- else -}}
{{- .Values.hub.publicURL -}}
{{- end -}}
{{- end }}

{{/*
The origin browsers send for hub.publicURL: scheme://host[:port], never the
path. The hub compares it with the Origin header. With no path it is the value
as written.
*/}}
{{- define "radar-hub.publicURLOrigin" -}}
{{- if include "radar-hub.basePath" . -}}
{{- $u := urlParse .Values.hub.publicURL -}}
{{- printf "%s://%s" $u.scheme $u.host -}}
{{- else -}}
{{- .Values.hub.publicURL -}}
{{- end -}}
{{- end }}

{{/*
Whether MCP clients are sent to the RFC 9728 metadata address for a hub under
a path. That address is /.well-known/oauth-protected-resource followed by the
path, so it sits outside the path and the Ingress or HTTPRoute has to route it
separately. Returns "true" or "".
*/}}
{{- define "radar-hub.mcpMetadataOutsideBasePath" -}}
{{- if and .Values.auth.oidc.mcpOAuth.enabled (include "radar-hub.basePath" .) -}}
true
{{- end -}}
{{- end }}

{{/*
Whether hub.publicURL names this machine: localhost, a *.localhost name,
127.x.x.x, [::1], or the unspecified 0.0.0.0 and [::], with any port. Such a
hub has no public address and is opened with kubectl port-forward. The hub
uses the same list. Returns "true" or "".
*/}}
{{- define "radar-hub.publicURLIsLoopback" -}}
{{- $h := include "radar-hub.publicURLHost" . -}}
{{- if or (eq $h "localhost") (hasSuffix ".localhost" $h) (regexMatch "^127\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}$" $h) (eq $h "[::1]") (eq $h "0.0.0.0") (eq $h "[::]") -}}
true
{{- end -}}
{{- end }}

{{/*
Whether something other than port-forward serves hub.publicURL: an Ingress,
a Gateway, or a LoadBalancer web Service (kind and Docker Desktop publish
these on localhost). Returns "true" or "".
*/}}
{{- define "radar-hub.publicURLFronted" -}}
{{- if or .Values.ingress.enabled .Values.httpRoute.enabled (eq .Values.service.web.type "LoadBalancer") -}}
true
{{- end -}}
{{- end }}

{{/*
The --address for kubectl port-forward to a localhost hub.publicURL, without
brackets, or "" when the default is enough. kubectl binds only 127.0.0.1 and
::1 by default, which covers localhost and *.localhost too; any other IP
literal has to be named.
*/}}
{{- define "radar-hub.portForwardAddress" -}}
{{- $h := include "radar-hub.publicURLHost" . -}}
{{- $isIP := or (hasPrefix "[" $h) (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$" $h) -}}
{{- if and $isIP (ne $h "127.0.0.1") (ne $h "[::1]") -}}
{{- trimPrefix "[" $h | trimSuffix "]" -}}
{{- end -}}
{{- end }}

{{/*
Whether the web pod serves its self-signed https listener. On for
web.tls.selfSigned, and also whenever a Radar agent in this cluster may dial
it: web.tls.inCluster, a localhost hub.publicURL, or a registered local
cluster. It then
stays up when public traffic moves to an Ingress or Gateway, which keep using
the plain-http port.
Returns "true" or "".
*/}}
{{- define "radar-hub.inClusterTLS" -}}
{{- if or .Values.web.tls.selfSigned .Values.web.tls.inCluster (include "radar-hub.publicURLIsLoopback" .) .Values.localCluster.id .Values.localCluster.existingSecret -}}
true
{{- end -}}
{{- end }}

{{/*
In-cluster DNS name of the web Service.
*/}}
{{- define "radar-hub.webServiceFQDN" -}}
{{- printf "%s.%s.svc.%s" (include "radar-hub.webName" .) .Release.Namespace .Values.clusterDomain -}}
{{- end }}

{{/*
Address a Radar agent in this cluster dials to reach the hub: the web
Service's self-signed https port, by in-cluster FQDN, under
radar-hub.basePath like the public agent address. Only meaningful when
radar-hub.inClusterTLS is on, because the plain-http port carries no wss.
*/}}
{{- define "radar-hub.inClusterAgentURL" -}}
{{- $port := int (.Values.service.web.tlsPort | default 443) -}}
{{- $host := include "radar-hub.webServiceFQDN" . -}}
{{- $basePath := include "radar-hub.basePath" . -}}
{{- if eq $port 443 -}}
{{- printf "wss://%s%s/agent" $host $basePath -}}
{{- else -}}
{{- printf "wss://%s:%d%s/agent" $host $port $basePath -}}
{{- end -}}
{{- end }}

{{/*
The host the web pod's self-signed certificate names: hub.publicURL's host
without the port. An IPv6 host goes without its URL brackets, the form the
web image passes to OpenSSL as IP:<address>.
*/}}
{{- define "radar-hub.webTLSHost" -}}
{{- regexReplaceAll ":[0-9]+$" (urlParse .Values.hub.publicURL).host "" | trimPrefix "[" | trimSuffix "]" -}}
{{- end }}

{{/*
Name of the Secret holding the web pod's certificate: web.tls.existingSecret,
or the one this chart renders.
*/}}
{{- define "radar-hub.webTLSSecretName" -}}
{{- default (printf "%s-web-tls" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-") .Values.web.tls.existingSecret -}}
{{- end }}

{{/*
Whether the hub's public address is served by the web pod's own certificate
(web.tls.selfSigned), as opposed to an Ingress, Gateway or load balancer with
its own certificate in front of it. Only then is that certificate the one an
agent must trust to reach the hub. Returns "true" or "".
*/}}
{{- define "radar-hub.webTLSIsPublic" -}}
{{- if .Values.web.tls.selfSigned -}}
true
{{- end -}}
{{- end }}

{{/*
White-label logos (branding.logo / branding.logoDark): base64 image data with
any whitespace removed, so a value pasted from `base64` with line breaks works.
*/}}
{{- define "radar-hub.brandingLogo" -}}
{{- .Values.branding.logo | default "" | nospace -}}
{{- end }}

{{- define "radar-hub.brandingLogoDark" -}}
{{- .Values.branding.logoDark | default "" | nospace -}}
{{- end }}

{{/* "true" when either logo is set. */}}
{{- define "radar-hub.brandingLogos" -}}
{{- if or (include "radar-hub.brandingLogo" .) (include "radar-hub.brandingLogoDark" .) -}}true{{- end -}}
{{- end }}

{{- define "radar-hub.brandingName" -}}
{{- printf "%s-branding" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- /* The OIDC issuer's CA bundle (auth.oidc.caBundle*), mounted into the hub
       and named by RADAR_HUB_OIDC_CA_FILE. Only with OIDC on. */}}
{{- define "radar-hub.oidcCABundle" -}}
{{- $o := .Values.auth.oidc -}}
{{- if and $o.issuer (or $o.caBundle $o.caBundleExistingConfigMap $o.caBundleExistingSecret) -}}true{{- end -}}
{{- end }}

{{- define "radar-hub.oidcCAName" -}}
{{- printf "%s-oidc-ca" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}
