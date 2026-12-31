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
Secret holding the generated OIDC client secret (auth.oidc.clientSecretGenerate),
key client-secret. Its own Secret, apart from the chart's main one, so an
identity provider can be pointed at it.
*/}}
{{- define "radar-hub.oidcClientSecretName" -}}
{{- printf "%s-oidc-client" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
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
The claim the bundled Postgres StatefulSet uses: Kubernetes names it
<template name>-<StatefulSet name>-<pod number>.
*/}}
{{- define "radar-hub.bundledPostgresClaimName" -}}
data-{{ include "radar-hub.bundledPostgresName" . }}-0
{{- end }}

{{/*
"true" when this release creates the claim: it doesn't exist yet, or this
release already owns it. A claim the StatefulSet made itself (charts up to
1.19.0) isn't owned by any release, and Helm would refuse to install over it.
Takes a dict: root, claim (the lookup result).
*/}}
{{- define "radar-hub.bundledPostgresOwnsClaim" -}}
{{- if not .claim -}}
true
{{- else if eq (dig "metadata" "annotations" "meta.helm.sh/release-name" "" .claim) .root.Release.Name -}}
true
{{- end -}}
{{- end }}

{{/*
The size of the bundled Postgres disk. For a claim this release doesn't own,
that is the claim's own size, not the value.
*/}}
{{- define "radar-hub.bundledPostgresDiskSize" -}}
{{- $claim := lookup "v1" "PersistentVolumeClaim" .Release.Namespace (include "radar-hub.bundledPostgresClaimName" .) -}}
{{- if include "radar-hub.bundledPostgresOwnsClaim" (dict "root" . "claim" $claim) -}}
{{- .Values.postgres.bundled.persistence.size -}}
{{- else -}}
{{- $claim.spec.resources.requests.storage -}}
{{- end -}}
{{- end }}

{{/*
The major version in a Postgres image's tag, "17" for postgres:17.2-alpine.
Empty when the tag doesn't say.
*/}}
{{- define "radar-hub.postgresMajor" -}}
{{- $tag := regexReplaceAll "@.*$" . "" | regexFind ":[^:/]+$" | trimPrefix ":" -}}
{{- regexFind "^[0-9]{2}([.-]|$)" $tag | trimSuffix "." | trimSuffix "-" -}}
{{- end }}

{{/*
The major version the bundled database was created on. Empty on a new install,
and when it can't be told. The Secret records it because the Secret stays with
the disk after an uninstall. Charts up to 1.19.0 didn't record it, so there it
comes from the running StatefulSet.
*/}}
{{- define "radar-hub.bundledPostgresCreatedMajor" -}}
{{- $name := include "radar-hub.bundledPostgresName" . -}}
{{- $secret := lookup "v1" "Secret" .Release.Namespace $name -}}
{{- $major := dig "metadata" "annotations" "radar-hub.skyhook.io/postgres-major" "" $secret -}}
{{- if not $major -}}
  {{- with lookup "apps/v1" "StatefulSet" .Release.Namespace $name -}}
    {{- $major = include "radar-hub.postgresMajor" (index .spec.template.spec.containers 0).image -}}
  {{- end -}}
{{- end -}}
{{- $major -}}
{{- end }}

{{/*
The bundled Postgres image. One major version can't open a database created on
another, so an existing database stays on its own unless the user moved it.
*/}}
{{- define "radar-hub.bundledPostgresImage" -}}
{{- $image := .Values.postgres.bundled.image -}}
{{- $created := include "radar-hub.bundledPostgresCreatedMajor" . -}}
{{- if $image -}}
  {{- $major := include "radar-hub.postgresMajor" $image -}}
  {{- if and $created $major (ne $created $major) -}}
    {{- fail (printf "postgres.bundled.image is %q, but this database was created on Postgres %s and Postgres %s can't open it. Nothing was changed. To stay on %s, leave postgres.bundled.image empty or set an image of Postgres %s. To move to %s, see \"Bundled Postgres version\" in the chart README." $image $created $major $created $created $major) -}}
  {{- end -}}
  {{- $name := include "radar-hub.bundledPostgresName" . -}}
  {{- if and (not $created) $major (ne $major "17") (lookup "v1" "Secret" .Release.Namespace $name) (lookup "v1" "PersistentVolumeClaim" .Release.Namespace (include "radar-hub.bundledPostgresClaimName" .)) (not (lookup "apps/v1" "StatefulSet" .Release.Namespace $name)) -}}
    {{- /* Uninstalled while on a chart up to 1.19.0, which ran 17 by default. */ -}}
    {{- fail (printf "postgres.bundled.image is %q, but the kept database disk has no recorded version. Charts up to 1.19.0 created it on Postgres 17 by default, and Postgres %s can't open that. Nothing was changed. To use version 17, leave postgres.bundled.image empty. If you know the database is on %s, record that and try again: kubectl -n %s annotate secret %s radar-hub.skyhook.io/postgres-major=%s" $image $major $major .Release.Namespace $name $major) -}}
  {{- end -}}
  {{- $image -}}
{{- else if $created -}}
  {{- printf "postgres:%s-alpine" $created -}}
{{- else if lookup "v1" "Secret" .Release.Namespace (include "radar-hub.bundledPostgresName" .) -}}
  {{- /* Uninstalled while on a chart up to 1.19.0, which ran 17. */ -}}
  postgres:17-alpine
{{- else -}}
  postgres:18-alpine
{{- end -}}
{{- end }}

{{/*
"true" when the chart creates a CloudNativePG Cluster. The block is absent after
`helm upgrade --reuse-values` from an older chart, which counts as off.
*/}}
{{- define "radar-hub.cnpgEnabled" -}}
{{- if dig "cnpg" "enabled" false .Values.postgres -}}
true
{{- end -}}
{{- end }}

{{/*
Name of the Cluster the chart creates. CloudNativePG allows 50 characters.
*/}}
{{- define "radar-hub.cnpgClusterName" -}}
{{- printf "%s-db" (include "radar-hub.fullname" . | trunc 47 | trimSuffix "-") }}
{{- end }}

{{/*
10% of a disk size, in the MB Postgres settings use. Empty when the size isn't a
plain Kubernetes quantity of Mi or more.
*/}}
{{- define "radar-hub.tenthOfDiskMB" -}}
{{- $factor := get (dict "Mi" 1.0 "Gi" 1024.0 "Ti" 1048576.0 "M" 0.953674 "G" 953.674316 "T" 953674.316406) (regexFind "[A-Za-z]+$" (toString .)) -}}
{{- $number := regexFind "^[0-9]+(\\.[0-9]+)?" (toString .) -}}
{{- if and $factor $number -}}
{{- mulf (float64 $number) $factor 0.1 | floor | int64 -}}
{{- end -}}
{{- end }}

{{/*
The whole spec of the Cluster, as YAML. Everything that needs one of its fields
reads it from here, so postgres.cnpg.extraSpec counts everywhere.
*/}}
{{- define "radar-hub.cnpgSpec" -}}
{{- $cnpg := .Values.postgres.cnpg -}}
{{- $extra := deepCopy ($cnpg.extraSpec | default dict) -}}
{{- /* The defaults repeat values.yaml for `helm upgrade --reuse-values` from an
       older chart, which has none of them. */ -}}
{{- $storage := dict "size" (dig "storage" "size" "20Gi" $cnpg) -}}
{{- with dig "storage" "storageClass" "" $cnpg -}}
{{- $_ := set $storage "storageClass" . -}}
{{- end -}}
{{- /* The major version is pinned here and must stay 18. CloudNativePG's own
       default moves to the next major with the operator, and a higher major in
       this line would make a normal `helm upgrade` stop the database and run
       pg_upgrade on it. */ -}}
{{- $spec := dict
      "instances" ($cnpg.instances | default 3)
      "imageName" ($cnpg.image | default "ghcr.io/cloudnative-pg/postgresql:18.7-minimal-trixie")
      "storage" $storage -}}
{{- with .Values.imagePullSecrets -}}
{{- $_ := set $spec "imagePullSecrets" . -}}
{{- end -}}
{{- with $cnpg.resources -}}
{{- $_ := set $spec "resources" . -}}
{{- end -}}
{{- $owner := dict "database" "radar_hub" "owner" "radar_hub" -}}
{{- with $extra.bootstrap -}}
{{- /* CloudNativePG accepts one bootstrap method, and makes the Secret the hub
       reads only for a database and owner it knows and a password it chose. */ -}}
{{- if or (ne (len .) 1) (not .recovery) -}}
{{- fail "postgres.cnpg.extraSpec.bootstrap can only be a recovery, to restore from a backup. Without it the chart creates an empty database." -}}
{{- end -}}
{{- if .recovery.secret -}}
{{- fail "postgres.cnpg.extraSpec.bootstrap.recovery.secret is not supported: CloudNativePG would not create the Secret the hub reads its connection from. Remove it, and CloudNativePG generates the password." -}}
{{- end -}}
{{- $_ := set $extra "bootstrap" (dict "recovery" (merge (deepCopy .recovery) $owner)) -}}
{{- else -}}
{{- /* CloudNativePG's default locale is C, where lower() and ILIKE only work on
       English letters. It can't be changed once the database exists. */ -}}
{{- $_ := set $spec "bootstrap" (dict "initdb" (merge (dict "encoding" "UTF8" "localeProvider" "builtin" "builtinLocale" "C.UTF-8") $owner)) -}}
{{- end -}}
{{- $spec = mergeOverwrite $spec $extra -}}
{{- if and (eq (int $spec.instances) 1) (not (hasKey $spec "enablePDB")) -}}
{{- /* With one instance there is nothing to fail over to, and the operator's
       PodDisruptionBudget would block draining its node. */ -}}
{{- $_ := set $spec "enablePDB" false -}}
{{- end -}}
{{- /* Postgres keeps write-ahead log for a standby that is down, without limit
       by default, until the primary's disk is full. A standby past the limit still
       counts as ready. Don't fix that with a `streaming` readiness probe: when the
       primary dies while the operator is away, no standby is ready, and
       CloudNativePG then never promotes one. */ -}}
{{- with include "radar-hub.tenthOfDiskMB" (dig "walStorage" "size" $spec.storage.size $spec) -}}
{{- $limit := dict "postgresql" (dict "parameters" (dict "max_slot_wal_keep_size" (printf "%sMB" .))) -}}
{{- $spec = merge $spec $limit -}}
{{- end -}}
{{- toYaml $spec -}}
{{- end }}

{{/*
Postgres DSN source resolution. Returns the secretName + key the hub
Deployment (main container + migrate initContainer) pulls HUB_DB_DSN from.
Kept in one place so both stay in sync.

Resolution (exactly one is valid — enforced by the guard in secret.yaml):
  1. bundled.enabled           → chart-managed bundled Secret, key "dsn"
  2. cnpg.enabled              → "<cluster>-app", which CloudNativePG creates, key "uri"
  3. external.existingSecret   → that Secret, key = external.secretKey | "dsn"
  4. external.cnpgCluster      → "<cluster>-app" (CNPG default), key = external.secretKey | "uri"
*/}}
{{- define "radar-hub.postgresSecretRef" -}}
{{- if .Values.postgres.bundled.enabled -}}
name: {{ include "radar-hub.bundledPostgresName" . | quote }}
key: dsn
{{- else if include "radar-hub.cnpgEnabled" . -}}
name: {{ printf "%s-app" (include "radar-hub.cnpgClusterName" .) | quote }}
key: uri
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
Whether MCP clients also look up the hub's own sign-in server outside the path.
With auth.oidc.mcpOAuth.server=hub its issuer is <hub.publicURL>/api/oauth, and
clients read its metadata at /.well-known/oauth-authorization-server and
/.well-known/openid-configuration followed by the path, then /api/oauth.
Returns "true" or "".
*/}}
{{- define "radar-hub.mcpAuthServerMetadataOutsideBasePath" -}}
{{- if and (include "radar-hub.mcpMetadataOutsideBasePath" .) (eq .Values.auth.oidc.mcpOAuth.server "hub") -}}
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

{{/*
Cluster API join. The controller's Deployment, ServiceAccount and RBAC share
one name. The ConfigMap it writes and the hub mounts has its own.
*/}}
{{- define "radar-hub.capiKeysyncName" -}}
{{- printf "%s-capi-keysync" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "radar-hub.clusterAPIJoinConfigMapName" -}}
{{- printf "%s-cluster-api-join" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Whether Cluster API join is on. The map is absent when upgrading with
--reuse-values from a release that predates it. Returns "true" or "".
*/}}
{{- define "radar-hub.clusterAPIJoinEnabled" -}}
{{- if (.Values.clusterAPIJoin | default dict).enabled -}}
true
{{- end -}}
{{- end }}

{{/*
The ServiceAccounts the hub accepts tokens from, as a list:
clusterAPIJoin.serviceAccounts, plus the ones clusterAPIJoin.radar installs Radar as.
With nothing listed, it is what clusterAPIJoin.radar installs when that is on, and
radar/radar (the Radar chart's default install) when it is off.
*/}}
{{- define "radar-hub.clusterAPIJoinServiceAccounts" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- $accounts := $caj.serviceAccounts | default list -}}
{{- if include "radar-hub.installRadarEnabled" . -}}
{{- range $sa := include "radar-hub.installRadarServiceAccounts" . | fromJsonArray -}}
{{- if not (has $sa $accounts) -}}
{{- $accounts = append $accounts $sa -}}
{{- end -}}
{{- end -}}
{{- else if not $accounts -}}
{{- $accounts = list "radar/radar" -}}
{{- end -}}
{{- toJson $accounts -}}
{{- end }}

{{/*
The platform the hub runs on (top-level platform): "" or "nkp".
*/}}
{{- define "radar-hub.platform" -}}
{{- .Values.platform | default "" | toString -}}
{{- end }}

{{/*
Whether NKP's per-person access is on: Cluster API join with platform nkp and
auth.oidc.clusterAccess=token. The controller then reads each cluster's
audience from NKP and adds the hub to each cluster's Dex client, and Radar
sends people's calls to NKP's kube-oidc-proxy. Returns "true" or "".
*/}}
{{- define "radar-hub.nkpTokenMode" -}}
{{- if and (include "radar-hub.clusterAPIJoinEnabled" .) (eq (include "radar-hub.platform" .) "nkp") (eq (include "radar-hub.clusterAccess" .) "token") -}}
true
{{- end -}}
{{- end }}

{{/*
Whether Radar goes into the namespace named like each Cluster object's own:
clusterAPIJoin.radar.namespaceFromCluster, or platform nkp. Returns "true" or
"".
*/}}
{{- define "radar-hub.installRadarNamespaceFromCluster" -}}
{{- $ir := (.Values.clusterAPIJoin | default dict).radar | default dict -}}
{{- if or (eq (include "radar-hub.platform" .) "nkp") (eq (toString $ir.namespaceFromCluster) "true") -}}
true
{{- end -}}
{{- end }}

{{/*
Whether the chart installs Radar on the workload clusters. Returns "true" or
"". The validation below refuses it without clusterAPIJoin.enabled.
*/}}
{{- define "radar-hub.installRadarEnabled" -}}
{{- if ((.Values.clusterAPIJoin | default dict).radar | default dict).enabled -}}
true
{{- end -}}
{{- end }}

{{/*
Name of the HelmChartProxy object in each watched namespace.
*/}}
{{- define "radar-hub.installRadarName" -}}
{{- printf "%s-install-radar" (include "radar-hub.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Name of the ServiceAccount the Radar chart creates on a workload cluster. It
repeats the Radar chart's own rule: the release name when that contains
"radar" (or nameOverride), else <release>-radar; fullnameOverride and
serviceAccount.name in clusterAPIJoin.radar.values win, as they do there. The chart's
tests render the Radar chart to check the two agree.
*/}}
{{- define "radar-hub.installRadarServiceAccountName" -}}
{{- $ir := (.Values.clusterAPIJoin | default dict).radar | default dict -}}
{{- $values := $ir.values | default dict -}}
{{- $sa := $values.serviceAccount | default dict -}}
{{- $release := $ir.releaseName | default "radar" | toString -}}
{{- $fullname := "" -}}
{{- if $values.fullnameOverride -}}
{{- $fullname = $values.fullnameOverride | toString | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := $values.nameOverride | default "radar" | toString -}}
{{- if contains $name $release -}}
{{- $fullname = $release | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $fullname = printf "%s-%s" $release $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- if and (hasKey $sa "create") (not $sa.create) -}}
{{- $sa.name | default "default" | toString -}}
{{- else -}}
{{- $sa.name | default $fullname | toString -}}
{{- end -}}
{{- end }}

{{/*
The namespace Radar is installed in on the workload clusters, for the Cluster
objects of one watched namespace. Call with (dict "root" $ "namespace" <ns>).
*/}}
{{- define "radar-hub.installRadarNamespace" -}}
{{- $ir := (.root.Values.clusterAPIJoin | default dict).radar | default dict -}}
{{- if include "radar-hub.installRadarNamespaceFromCluster" .root -}}
{{- .namespace -}}
{{- else -}}
{{- $ir.namespace | default "radar" | toString -}}
{{- end -}}
{{- end }}

{{/*
The ServiceAccounts clusterAPIJoin.radar installs Radar as, each as
<namespace>/<serviceaccount>, as a list.
*/}}
{{- define "radar-hub.installRadarServiceAccounts" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- $ir := $caj.radar | default dict -}}
{{- $name := include "radar-hub.installRadarServiceAccountName" . -}}
{{- $accounts := list -}}
{{- if and $caj.allNamespaces (not (include "radar-hub.installRadarNamespaceFromCluster" .)) -}}
{{- $accounts = append $accounts (printf "%s/%s" ($ir.namespace | default "radar" | toString) $name) -}}
{{- end -}}
{{- range $ns := $caj.namespaces | default list -}}
{{- $sa := printf "%s/%s" (include "radar-hub.installRadarNamespace" (dict "root" $ "namespace" $ns)) $name -}}
{{- if not (has $sa $accounts) -}}
{{- $accounts = append $accounts $sa -}}
{{- end -}}
{{- end -}}
{{- toJson $accounts -}}
{{- end }}

{{/*
The ServiceAccount name the hub accepts in each Cluster's own namespace, and
only for that Cluster: set when Radar is installed into the namespace of each
Cluster and the namespaces are not listed (clusterAPIJoin.allNamespaces).
*/}}
{{- define "radar-hub.installRadarServiceAccountInClusterNamespace" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- if and (include "radar-hub.installRadarEnabled" .) $caj.allNamespaces (include "radar-hub.installRadarNamespaceFromCluster" .) -}}
{{- include "radar-hub.installRadarServiceAccountName" . -}}
{{- end -}}
{{- end }}

{{/*
The certificate Radar on the workload clusters must trust to reach the hub,
as PEM: clusterAPIJoin.radar.caBundle when set, else the certificate in the chart's
own web-tls Secret when that is the one hub.publicURL serves
(web.tls.selfSigned without web.tls.existingSecret). Empty otherwise: the
chart cannot read a certificate an Ingress, a Gateway or an existing Secret
holds.
*/}}
{{- define "radar-hub.installRadarCABundle" -}}
{{- $ir := (.Values.clusterAPIJoin | default dict).radar | default dict -}}
{{- if $ir.caBundle -}}
{{- $ir.caBundle | toString | trim -}}
{{- else if and (include "radar-hub.webTLSIsPublic" .) (not .Values.web.tls.existingSecret) -}}
{{- (include "radar-hub.webTLSCert" . | fromJson).crt | b64dec | trim -}}
{{- end -}}
{{- end }}

{{/*
The hub's cluster access mode: roles, idp or token. Empty means roles.
*/}}
{{- define "radar-hub.clusterAccess" -}}
{{- (((.Values.auth | default dict).oidc | default dict).clusterAccess | default "roles") | toString -}}
{{- end }}

{{/*
Refuses an clusterAPIJoin.radar configuration that cannot work. Renders nothing.
Called from radar-hub.clusterAPIJoinValidate.
*/}}
{{- define "radar-hub.installRadarValidate" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- $ir := $caj.radar | default dict -}}
{{- range $key := list "enabled" "namespaceFromCluster" -}}
{{- if and (hasKey $ir $key) (not (kindIs "bool" (get $ir $key))) -}}
{{- fail (printf "clusterAPIJoin.radar.%s must be true or false without quotes, got %q. With --set-string it becomes text; use --set clusterAPIJoin.radar.%s=true or false." $key (toString (get $ir $key)) $key) -}}
{{- end -}}
{{- end -}}
{{- if $ir.enabled -}}
{{- $prefix := "clusterAPIJoin.radar" -}}
{{- if not $caj.enabled -}}
{{- fail (printf "%s.enabled needs clusterAPIJoin.enabled=true: Radar is installed on the clusters in clusterAPIJoin.namespaces and joins the hub through Cluster API join" $prefix) -}}
{{- end -}}
{{- /* With a namespace list the derived <namespace>/<name> entries go
       through the clusterAPIJoin.serviceAccounts checks; this case has none. */ -}}
{{- if eq (include "radar-hub.installRadarServiceAccountInClusterNamespace" .) "default" -}}
{{- fail (printf "%s.values runs Radar as the \"default\" ServiceAccount, which the hub refuses because every pod without its own ServiceAccount runs as it. Leave serviceAccount.create on, or set serviceAccount.name to a dedicated ServiceAccount" $prefix) -}}
{{- end -}}
{{- $url := urlParse (.Values.hub.publicURL | toString) -}}
{{- if or (ne $url.scheme "https") (include "radar-hub.publicURLIsLoopback" .) -}}
{{- fail (printf "%s needs hub.publicURL to be an https address the workload clusters can reach, got %q: Radar on each cluster dials it and refuses plain http" $prefix (.Values.hub.publicURL | toString)) -}}
{{- end -}}
{{- $chart := $ir.chart | default dict -}}
{{- if not (regexMatch "^(oci|https)://[^\\s]+$" ($chart.repoURL | default "" | toString)) -}}
{{- fail (printf "%s.chart.repoURL is %q - give the repository that holds the Radar chart, starting with oci:// or https://, e.g. oci://ghcr.io/skyhook-io/charts" $prefix ($chart.repoURL | default "" | toString)) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9._/]*[a-z0-9])?$" ($chart.name | default "" | toString)) -}}
{{- fail (printf "%s.chart.name is %q - give the Radar chart's name in that repository, e.g. radar" $prefix ($chart.name | default "" | toString)) -}}
{{- end -}}
{{- /* A fixed namespace would put <namespace>/<name> in the global list,
       accepted for every cluster: a workspace user who can run pods in that
       namespace on the management cluster could join as it. */ -}}
{{- if eq (include "radar-hub.platform" .) "nkp" -}}
{{- if $ir.namespace -}}
{{- fail (printf "platform=nkp and %s.namespace are both set: on NKP Radar is installed in each Cluster's namespace, where that cluster's kube-oidc-proxy runs. Remove %s.namespace" $prefix $prefix) -}}
{{- end -}}
{{- if include "radar-hub.nkpTokenMode" . -}}
{{- $userURL := (((($ir.values | default dict).auth | default dict).userTokenServer | default dict).url | default "" | toString) -}}
{{- if $userURL -}}
{{- fail (printf "platform=nkp and %s.values.auth.userTokenServer.url are both set: with auth.oidc.clusterAccess=token platform nkp points Radar at each cluster's kube-oidc-proxy. Remove auth.userTokenServer.url from %s.values; a CA of your own there still works" $prefix $prefix) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $namespace := $ir.namespace | default "radar" | toString -}}
{{- if and (not (include "radar-hub.installRadarNamespaceFromCluster" .)) (not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $namespace)) -}}
{{- fail (printf "%s.namespace is %q, which is not a namespace name - use lower-case letters, digits and \"-\". The add-on provider does not fill in templates in this field; to install Radar in the namespace named like each Cluster object's namespace, set %s.namespaceFromCluster=true" $prefix $namespace $prefix) -}}
{{- end -}}
{{- $release := $ir.releaseName | default "radar" | toString -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,51}[a-z0-9])?$" $release) -}}
{{- fail (printf "%s.releaseName is %q - give a Helm release name: lower-case letters, digits and \"-\", at most 53 characters. The add-on provider does not fill in templates in this field" $prefix $release) -}}
{{- end -}}
{{- if not ($chart.version | default "" | toString) -}}
{{- fail (printf "%s.chart.version is empty - set the Radar chart version to install on the clusters, e.g. --set-string %s.chart.version=1.24.2, or remove the setting to use the default. Radar 1.24.2 or later joins this way" $prefix $prefix) -}}
{{- end -}}
{{- $radarCloud := (($ir.values | default dict).cloud | default dict) -}}
{{- range $key := list "clusterName" "clusterNamePrefix" "clusterNameSuffix" -}}
{{- if hasKey $radarCloud $key -}}
{{- fail (printf "%s.values sets cloud.%s, which Radar refuses when it joins with its ServiceAccount token: the hub names each cluster after its Cluster object. Remove cloud.%s from %s.values" $prefix $key $key $prefix) -}}
{{- end -}}
{{- end -}}
{{- /* Cluster access. The installer sets what each mode needs; an override
       that contradicts the mode would install Radar the hub can't use. */ -}}
{{- $radarValues := $ir.values | default dict -}}
{{- $radarAuth := ternary $radarValues.auth dict (kindIs "map" $radarValues.auth) -}}
{{- $credentials := toString ((get $radarAuth "kubernetesCredentials") | default "") -}}
{{- $defaultRbac := ternary $radarCloud.defaultRbac dict (kindIs "map" $radarCloud.defaultRbac) -}}
{{- $access := include "radar-hub.clusterAccess" . -}}
{{- if eq $access "token" -}}
{{- if and (hasKey $radarAuth "kubernetesCredentials") (ne $credentials "user-token") -}}
{{- fail (printf "%s.values sets auth.kubernetesCredentials=%q, but with auth.oidc.clusterAccess=token Radar must call the API server with each person's own token: the hub refuses a cluster whose Radar does anything else. Remove auth.kubernetesCredentials from %s.values; the chart sets it to user-token" $prefix $credentials $prefix) -}}
{{- end -}}
{{- if and (hasKey $defaultRbac "create") (ne (toString $defaultRbac.create) "false") -}}
{{- fail (printf "%s.values sets cloud.defaultRbac.create=%s, but with auth.oidc.clusterAccess=token Radar refuses the hub-role bindings: people's access comes from your own RBAC on their Kubernetes username and groups. Remove cloud.defaultRbac.create from %s.values; the chart sets it to false" $prefix (toString $defaultRbac.create) $prefix) -}}
{{- end -}}
{{- else if eq $credentials "user-token" -}}
{{- fail (printf "%s.values sets auth.kubernetesCredentials=user-token, but the hub sends people's own tokens to clusters only with auth.oidc.clusterAccess=token, and it is %s. Remove auth.kubernetesCredentials from %s.values, or set auth.oidc.clusterAccess=token" $prefix $access $prefix) -}}
{{- end -}}
{{- $saName := include "radar-hub.installRadarServiceAccountName" . -}}
{{- if contains "{{" $saName -}}
{{- fail (printf "%s.values sets Radar's ServiceAccount name to %q, which the add-on provider fills in per cluster. The hub accepts exact ServiceAccount names only - use a fixed fullnameOverride, nameOverride and serviceAccount.name" $prefix $saName) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Whether the controller's NetworkPolicy renders. On unless set to false.
Returns "true" or "".
*/}}
{{- define "radar-hub.clusterAPIJoinNetworkPolicyEnabled" -}}
{{- $np := (.Values.clusterAPIJoin | default dict).networkPolicy | default dict -}}
{{- if or (not (hasKey $np "enabled")) $np.enabled -}}
true
{{- end -}}
{{- end }}

{{/*
API server ports the controller's NetworkPolicy opens, as a list. Falls back
to 443 and 6443 only when the key is absent.
*/}}
{{- define "radar-hub.clusterAPIJoinAPIServerPorts" -}}
{{- $np := (.Values.clusterAPIJoin | default dict).networkPolicy | default dict -}}
{{- if hasKey $np "apiServerPorts" -}}
{{- toJson ($np.apiServerPorts | default list) -}}
{{- else -}}
{{- toJson (list 443 6443) -}}
{{- end -}}
{{- end }}

{{/*
Whether Cluster API join publishes a sign-in token audience per cluster: the
feature is on and clusterAPIJoin.tokenAudience names at least one place to
read the audience from, or platform nkp in token mode reads it from NKP.
Returns "true" or "".
*/}}
{{- define "radar-hub.clusterAPIJoinTokenAudienceEnabled" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- $ta := $caj.tokenAudience | default dict -}}
{{- if and $caj.enabled (or $ta.clusterAnnotation $ta.clusterLabel ($ta.fromObject | default dict).resource (include "radar-hub.nkpTokenMode" .)) -}}
true
{{- end -}}
{{- end }}

{{/*
Refuses a Cluster API join configuration that cannot work or that would trust
more than was asked for. Renders nothing. Included from secret.yaml with the
chart's other guards.
*/}}
{{- define "radar-hub.clusterAPIJoinValidate" -}}
{{- $caj := .Values.clusterAPIJoin | default dict -}}
{{- $np := $caj.networkPolicy | default dict -}}
{{- range $key := list "enabled" "allNamespaces" "trustByDefault" -}}
{{- if and (hasKey $caj $key) (not (kindIs "bool" (get $caj $key))) -}}
{{- fail (printf "clusterAPIJoin.%s must be true or false without quotes, got %q. With --set-string it becomes text; use --set clusterAPIJoin.%s=true or false." $key (toString (get $caj $key)) $key) -}}
{{- end -}}
{{- end -}}
{{- if and (hasKey $np "enabled") (not (kindIs "bool" $np.enabled)) -}}
{{- fail (printf "clusterAPIJoin.networkPolicy.enabled must be true or false without quotes, got %q. With --set-string it becomes text; use --set clusterAPIJoin.networkPolicy.enabled=true or false." (toString $np.enabled)) -}}
{{- end -}}
{{- $platform := include "radar-hub.platform" . -}}
{{- if and $platform (ne $platform "nkp") -}}
{{- fail (printf "platform is %q - leave it empty, or set nkp when the hub runs on Nutanix Kubernetes Platform (NKP)" $platform) -}}
{{- end -}}
{{- if not $caj.enabled -}}
{{- include "radar-hub.installRadarValidate" . -}}
{{- end -}}
{{- if $caj.enabled -}}
{{- $namespaces := $caj.namespaces | default list -}}
{{- if and (eq $platform "nkp") (not $caj.allNamespaces) -}}
{{- fail "platform=nkp needs clusterAPIJoin.allNamespaces=true: NKP keeps each workspace's clusters in that workspace's own namespace, so the hub watches every namespace. Set clusterAPIJoin.allNamespaces=true and leave clusterAPIJoin.namespaces empty" -}}
{{- end -}}
{{- if and (not $namespaces) (not $caj.allNamespaces) -}}
{{- fail "clusterAPIJoin.enabled needs to know where your Cluster objects are - list their namespaces in clusterAPIJoin.namespaces, or set clusterAPIJoin.allNamespaces=true to watch every namespace" -}}
{{- end -}}
{{- if and $namespaces $caj.allNamespaces -}}
{{- fail "clusterAPIJoin.namespaces and clusterAPIJoin.allNamespaces=true are both set - keep the namespace list and set allNamespaces=false, or empty the list to watch every namespace" -}}
{{- end -}}
{{- $seen := dict -}}
{{- range $i, $ns := $namespaces -}}
{{- if not (kindIs "string" $ns) -}}
{{- fail (printf "clusterAPIJoin.namespaces[%d] must be a namespace name, got %v" $i $ns) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $ns) -}}
{{- fail (printf "clusterAPIJoin.namespaces[%d] is %q, which is not a namespace name - use lower-case letters, digits and \"-\", one namespace per entry" $i $ns) -}}
{{- end -}}
{{- if hasKey $seen $ns -}}
{{- fail (printf "clusterAPIJoin.namespaces lists %q twice - remove the duplicate" $ns) -}}
{{- end -}}
{{- $_ := set $seen $ns true -}}
{{- end -}}
{{- include "radar-hub.installRadarValidate" . -}}
{{- $serviceAccounts := include "radar-hub.clusterAPIJoinServiceAccounts" . | fromJsonArray -}}
{{- range $i, $sa := $serviceAccounts -}}
{{- if not (kindIs "string" $sa) -}}
{{- fail (printf "clusterAPIJoin.serviceAccounts[%d] must be <namespace>/<serviceaccount>, e.g. radar/radar, got %v" $i $sa) -}}
{{- end -}}
{{- if contains "*" $sa -}}
{{- fail (printf "clusterAPIJoin.serviceAccounts[%d] is %q - wildcards are not accepted; name each ServiceAccount exactly, as <namespace>/<serviceaccount>" $i $sa) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?/[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$" $sa) -}}
{{- fail (printf "clusterAPIJoin.serviceAccounts[%d] is %q - write it as exactly <namespace>/<serviceaccount>, e.g. radar/radar" $i $sa) -}}
{{- end -}}
{{- if eq (last (splitList "/" $sa)) "default" -}}
{{- fail (printf "clusterAPIJoin.serviceAccounts[%d] is %q - the \"default\" ServiceAccount is refused because every pod without its own ServiceAccount runs as it; run Radar as a dedicated ServiceAccount and list that one" $i $sa) -}}
{{- end -}}
{{- end -}}
{{- range $i, $issuer := ($caj.issuers | default list) -}}
{{- if or (not (kindIs "string" $issuer)) (not $issuer) (regexMatch "[,[:space:]]" (toString $issuer)) -}}
{{- fail (printf "clusterAPIJoin.issuers[%d] is %q - give one issuer per entry, exactly as the workload cluster's API server sets it (--service-account-issuer), with no spaces or commas" $i (toString $issuer)) -}}
{{- end -}}
{{- end -}}
{{- if not (has ($caj.approval | default "auto") (list "auto" "manual")) -}}
{{- fail (printf "clusterAPIJoin.approval must be \"auto\" or \"manual\", got %q" (toString $caj.approval)) -}}
{{- end -}}
{{- if regexMatch "[,[:space:]]" (toString ($caj.organization | default "")) -}}
{{- fail (printf "clusterAPIJoin.organization is %q - set one organization id with no spaces or commas, or leave it empty on a hub with one organization" (toString $caj.organization)) -}}
{{- end -}}
{{- /* Token audience per cluster. */ -}}
{{- $ta := $caj.tokenAudience | default dict -}}
{{- $obj := $ta.fromObject | default dict -}}
{{- $objGroup := toString ($obj.group | default "") -}}
{{- $objVersion := toString ($obj.version | default "") -}}
{{- $objResource := toString ($obj.resource | default "") -}}
{{- $objFieldPath := toString ($obj.fieldPath | default "") -}}
{{- $tp := $ta.trustedPeer | default dict -}}
{{- $tpResource := toString ($tp.resource | default "") -}}
{{- if eq $platform "nkp" -}}
{{- /* An older hub's controller ignores the platform setting: Radar would
       go into the radar namespace and, in token mode, no cluster would get
       an audience. */ -}}
{{- $nkpTag := default .Chart.AppVersion .Values.image.hub.tag | toString -}}
{{- if not (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+([-+].*)?$" $nkpTag) -}}
{{- fail (printf "platform=nkp with clusterAPIJoin.enabled needs image.hub.tag to be a plain semver version of 1.18.2 or newer, for example 1.18.2. It resolves to %q, which this chart can't check. Tags such as a leading v, latest or a digest are refused because they can't be verified, not because they are necessarily old." $nkpTag) -}}
{{- end -}}
{{- if not (semverCompare (ternary ">=1.18.2-0" ">=1.18.2" (eq $nkpTag .Chart.AppVersion)) $nkpTag) -}}
{{- fail (printf "platform=nkp with clusterAPIJoin.enabled needs radar-hub 1.18.2 or later; image.hub.tag resolves to %q. An older Hub ignores the platform setting." $nkpTag) -}}
{{- end -}}
{{- /* NKP decides each cluster's audience and trusted peer; hand-set
       sources would fight it. */ -}}
{{- range $key := list "clusterAnnotation" "clusterLabel" "prefix" "suffix" "scopes" -}}
{{- if get $ta $key -}}
{{- fail (printf "platform=nkp and clusterAPIJoin.tokenAudience.%s are both set: with platform nkp each cluster's audience comes from NKP. Remove tokenAudience.%s" $key $key) -}}
{{- end -}}
{{- end -}}
{{- if or $objResource $objFieldPath -}}
{{- fail "platform=nkp and clusterAPIJoin.tokenAudience.fromObject are both set: with platform nkp each cluster's audience comes from NKP. Remove tokenAudience.fromObject" -}}
{{- end -}}
{{- if $tpResource -}}
{{- fail "platform=nkp and clusterAPIJoin.tokenAudience.trustedPeer are both set: with platform nkp the controller adds the hub to each cluster's Dex client itself. Remove tokenAudience.trustedPeer" -}}
{{- end -}}
{{- end -}}
{{- range $key := list "group" "version" "fieldPath" -}}
{{- if and (get $obj $key) (not $objResource) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.fromObject.%s is set but fromObject.resource is not, so the controller does not know which object to read - set fromObject.resource to the plural resource name, e.g. fleetclusters, or remove fromObject.%s" $key $key) -}}
{{- end -}}
{{- end -}}
{{- if and $objResource (not $objFieldPath) -}}
{{- fail "clusterAPIJoin.tokenAudience.fromObject.resource is set but fromObject.fieldPath is not, so the controller does not know which field holds the audience - set fromObject.fieldPath, e.g. status.oidcClient.name" -}}
{{- end -}}
{{- range $key := list "clusterAnnotation" "clusterLabel" -}}
{{- if regexMatch "[,[:space:]]" (toString (get $ta $key | default "")) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.%s is %q - give one key with no spaces or commas" $key (toString (get $ta $key))) -}}
{{- end -}}
{{- end -}}
{{- /* The group and resource go into an RBAC rule as they are, so only
       plain names pass: no wildcard, no list. */ -}}
{{- if not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*)?$" $objGroup) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.fromObject.group is %q - give one API group, e.g. fleet.example.com, or leave it empty for the core group" $objGroup) -}}
{{- end -}}
{{- if not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?)?$" $objVersion) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.fromObject.version is %q - give one API version, e.g. v1beta1, or leave it empty to use the version the API server prefers" $objVersion) -}}
{{- end -}}
{{- if not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?)?$" $objResource) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.fromObject.resource is %q - give one plural, lower-case resource name, e.g. fleetclusters" $objResource) -}}
{{- end -}}
{{- if not (regexMatch "^([A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*)?$" $objFieldPath) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.fromObject.fieldPath is %q - give field names joined by dots, e.g. status.oidcClient.name; list indexes are not supported" $objFieldPath) -}}
{{- end -}}
{{- /* The hub takes 8 scopes at most for one cluster and refuses the
       whole inventory beyond that. */ -}}
{{- if gt (len ($ta.scopes | default list)) 8 -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.scopes has %d entries - the hub takes 8 at most for one cluster. Remove some" (len $ta.scopes)) -}}
{{- end -}}
{{- range $i, $scope := ($ta.scopes | default list) -}}
{{- if or (not (kindIs "string" $scope)) (not $scope) (regexMatch "[,[:space:]]" (toString $scope)) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.scopes[%d] is %q - give one scope per entry, with no spaces or commas, e.g. audience:server:client_id:{audience}" $i (toString $scope)) -}}
{{- end -}}
{{- if not (contains "{audience}" $scope) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.scopes[%d] is %q - every scope must contain {audience}, so each cluster asks for its own. Put scopes that every sign-in needs in auth.oidc.scopes" $i $scope) -}}
{{- end -}}
{{- end -}}
{{- /* Trusted peer: the group, resource and namespace go into a Role as
       they are, so only plain names pass. */ -}}
{{- range $key := list "group" "version" "namespace" "fieldPath" "value" -}}
{{- if and (get $tp $key) (not $tpResource) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.%s is set but trustedPeer.resource is not, so the controller does not know which objects to change - set trustedPeer.resource to the plural resource name, e.g. oidcclients, or remove trustedPeer.%s" $key $key) -}}
{{- end -}}
{{- end -}}
{{- if $tpResource -}}
{{- /* The value read names the object to change, so it may come only
       from the other object. Anyone who can edit a Cluster can set an
       annotation or a label on it, and those are read first. */ -}}
{{- if not $objResource -}}
{{- fail "clusterAPIJoin.tokenAudience.trustedPeer needs tokenAudience.fromObject: the value read for a cluster is the name of the object to change, and only a field of another object may name it. Set fromObject.resource and fromObject.fieldPath, or remove trustedPeer" -}}
{{- end -}}
{{- range $key := list "clusterAnnotation" "clusterLabel" -}}
{{- if get $ta $key -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer can't be used with tokenAudience.%s: it is read before fromObject, and whoever can edit a Cluster object could then name any object to change. Clear tokenAudience.%s and read the audience from fromObject only, or remove trustedPeer" $key $key) -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $tpResource) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.resource is %q - give one plural, lower-case resource name, e.g. oidcclients" $tpResource) -}}
{{- end -}}
{{- if not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*)?$" (toString ($tp.group | default ""))) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.group is %q - give one API group, e.g. idp.example.com, or leave it empty for the core group" (toString $tp.group)) -}}
{{- end -}}
{{- if not (regexMatch "^([a-z0-9]([-a-z0-9]*[a-z0-9])?)?$" (toString ($tp.version | default ""))) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.version is %q - give one API version, e.g. v1, or leave it empty to use the version the API server prefers" (toString $tp.version)) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" (toString ($tp.namespace | default ""))) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.namespace is %q - give the one namespace that holds the objects to change, e.g. idp. The controller gets patch there and nowhere else" (toString ($tp.namespace | default ""))) -}}
{{- end -}}
{{- $tpFieldPath := toString ($tp.fieldPath | default "") -}}
{{- if or (not (regexMatch "^[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*$" $tpFieldPath)) (eq $tpFieldPath "metadata") (hasPrefix "metadata." $tpFieldPath) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.fieldPath is %q - give the list's field names joined by dots, e.g. spec.trustedPeers; list indexes and fields under metadata are not supported" $tpFieldPath) -}}
{{- end -}}
{{- $tpValue := toString ($tp.value | default .Values.auth.oidc.clientID | default "") -}}
{{- if or (not $tpValue) (regexMatch "[\"\\\\[:space:]]" $tpValue) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.trustedPeer.value is %q - give the one entry to add, as the identity provider knows this hub's client, with no spaces or quotes. Empty uses auth.oidc.clientID" $tpValue) -}}
{{- end -}}
{{- end -}}
{{- if include "radar-hub.clusterAPIJoinTokenAudienceEnabled" . -}}
{{- /* The hub can only use the audience where auth.oidc.clusterAudiences
       works: token mode, the ID token relayed, no MCP token exchange, and a
       hub that has per-cluster ID tokens. Same conditions as that value's
       guards in secret.yaml. */ -}}
{{- $oidc := .Values.auth.oidc -}}
{{- $subject := ternary "platform=nkp with auth.oidc.clusterAccess=token" "clusterAPIJoin.tokenAudience" (eq $platform "nkp") -}}
{{- if ne $oidc.clusterAccess "token" -}}
{{- fail "clusterAPIJoin.tokenAudience needs auth.oidc.clusterAccess=token: it chooses the token each cluster gets, and only token mode sends one." -}}
{{- end -}}
{{- if ne (default "id_token" $oidc.clusterToken) "id_token" -}}
{{- fail (printf "%s needs auth.oidc.clusterToken=id_token: the Hub can only ask for a per-cluster ID token." $subject) -}}
{{- end -}}
{{- $mcp := $oidc.mcpOAuth | default dict -}}
{{- if and $mcp.enabled ($mcp.tokenExchange | default dict).strategy -}}
{{- fail (printf "%s can't be used with auth.oidc.mcpOAuth.tokenExchange: the exchange gets one token for every cluster. Turn one of the two off." $subject) -}}
{{- end -}}
{{- /* platform nkp has its own, later minimum above. */ -}}
{{- if ne $platform "nkp" -}}
{{- $taTag := default .Chart.AppVersion .Values.image.hub.tag | toString -}}
{{- if not (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+([-+].*)?$" $taTag) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience needs image.hub.tag to be a plain semver version of 1.18.1 or newer, for example 1.18.1. It resolves to %q, which this chart can't check. Tags such as a leading v, latest or a digest are refused because they can't be verified, not because they are necessarily old." $taTag) -}}
{{- end -}}
{{- $taMinimum := ternary ">=1.18.1-0" ">=1.18.1" (eq $taTag .Chart.AppVersion) -}}
{{- if not (semverCompare $taMinimum $taTag) -}}
{{- fail (printf "clusterAPIJoin.tokenAudience needs radar-hub 1.18.1 or later; image.hub.tag resolves to %q. An older Hub has no per-cluster ID tokens and sends every cluster the same token." $taTag) -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- range $key := list "prefix" "suffix" "scopes" -}}
{{- if get $ta $key -}}
{{- fail (printf "clusterAPIJoin.tokenAudience.%s is set but nothing says where to read the audience from, so it does nothing - set clusterAnnotation, clusterLabel or fromObject, or remove %s" $key $key) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if include "radar-hub.clusterAPIJoinNetworkPolicyEnabled" . -}}
{{- if not (include "radar-hub.clusterAPIJoinAPIServerPorts" . | fromJsonArray) -}}
{{- fail "clusterAPIJoin.networkPolicy.apiServerPorts is empty, so the controller could not reach the Kubernetes API server - list its ports (443 and 6443 by default), or set clusterAPIJoin.networkPolicy.enabled=false" -}}
{{- end -}}
{{- range $i, $cidr := ($np.apiServerCIDRs | default list) -}}
{{- if not (regexMatch "^([0-9]{1,3}(\\.[0-9]{1,3}){3}/[0-9]{1,2}|[0-9A-Fa-f:]*:[0-9A-Fa-f:.]*/[0-9]{1,3})$" (toString $cidr)) -}}
{{- fail (printf "clusterAPIJoin.networkPolicy.apiServerCIDRs[%d] is %q - write an address range such as 10.0.0.10/32" $i (toString $cidr)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}
