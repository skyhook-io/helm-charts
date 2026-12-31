# Radar Hub Helm Chart

Self-hosted Radar Cloud control plane — Go API, React web app, and Postgres
(bundled evaluation database, a CloudNativePG cluster, or bring your own).

> **Maintainers**: this directory is the canonical source for the `radar-hub`
> chart. Edit it here. The release job in
> [`skyhook-dev/radar-hub`](https://github.com/skyhook-dev/radar-hub) only
> rewrites `version` and `appVersion` in `Chart.yaml`; everything else is owned
> by this repository. This is the opposite of the sibling `radar` chart, whose
> directory here is overwritten wholesale on every Radar release.

## Installation

```bash
helm repo add skyhook https://skyhook-io.github.io/helm-charts
helm repo update skyhook
helm upgrade --install radar-hub skyhook/radar-hub -n radar-hub --create-namespace
```

Full setup, configuration and upgrade guides:
<https://radarhq.io/docs/cloud/self-hosted>

## Versioning

This chart carries **two independent version numbers**. They are not the same
number and they are not expected to match.

| Field | Means | Set by |
|---|---|---|
| `appVersion` | The Hub release installed — the image tag for both `radar-hub` and `radar-hub-web` | The release job, from the Hub's git tag |
| `version` | The chart's own version — templates, values, defaults | Patch: the release job. Minor and major: by hand, in a pull request here |

**Why they differ.** A chart-only fix — a template change, a new value, a
corrected default — ships without any new Hub images. It still needs a new chart
version, so the chart advances while `appVersion` stays put. Over time the two
numbers drift apart. This is the normal arrangement for Helm charts; Argo CD,
Bitnami and most large chart repositories work the same way.

How the numbers move:

| Change | `version` | `appVersion` |
|---|---|---|
| New Hub release | patch +1 | the new Hub version |
| Chart fix, no new images | patch +1, by hand | unchanged |
| New or renamed values | minor +1, by hand | unchanged |
| Removed or breaking values | major +1, by hand | unchanged |

**To find out which Hub version a chart installs**, read its `appVersion`:

```bash
helm show chart skyhook/radar-hub --version 1.5.1 | grep appVersion
```

**Pinning.** `image.hub.tag` and `image.web.tag` default to `appVersion` when
left empty. Set them only to stage a specific release, and always set both to
the same tag — a mismatched Hub and Web pair is not a tested combination.

### Staging a chart change before the Hub release exists

Merging to `main` publishes: chart-releaser packages any chart whose version has
no matching tag. That is a problem when a chart change depends on a Hub build
that has not shipped yet — a published chart would offer a value its default
image ignores.

Give the chart a **prerelease version** instead:

```yaml
version: 1.7.0-rc.1     # staged, not offered to users
appVersion: "1.5.0"     # unchanged until the Hub release exists
```

Helm excludes prerelease versions from `helm install`, `helm upgrade` and
`helm search` unless `--devel` is passed or the exact version is named. So the
chart is published and reviewable, and an ordinary install still resolves to the
newest stable version:

```bash
helm search repo skyhook/radar-hub            # newest stable
helm search repo skyhook/radar-hub --devel    # includes staged versions
helm install radar-hub skyhook/radar-hub --version 1.7.0-rc.1   # opt in
```

The release job marks such versions as **Pre-release** on GitHub, so the Latest
badge stays on the newest stable release. That step must be on `main` before a
prerelease chart is merged; without it chart-releaser publishes the rc as an
ordinary release marked Latest.

**Promoting it.** When the Hub release lands, bump `version` to the stable
number and `appVersion` to that Hub version in the same change. Do not promote a
staged chart without moving `appVersion` — `image.hub.tag` defaults to it, so the
published chart would install a Hub that predates the feature the chart
configures.

## Joining clusters with enrollment keys

Radar agents join the hub with an enrollment key.

- **Create keys in the hub.** An owner opens Settings > Enrollment keys, creates a key, and gives it to the cluster installs that should use it.
- **Set a key in config for automation.** On a self-hosted hub you can also set an install key when you install the chart, for automation that installs Radar before anyone has signed in. Put it in `enrollment.key` (`rhe_` followed by 43 characters), or keep it in a Secret you manage and name it in `enrollment.existingSecret` (the Secret key defaults to `key`, change it with `enrollment.existingSecretKey`). Set only one of the two. Set `enrollment.trustByDefault=true` if a cluster that joins with this key should start out trusted (default `false`). The hub reads it from its config each time a cluster joins. Keys created in the hub have their own setting. Set `enrollment.approval=manual` if an owner should approve each new cluster that joins with this key on the Clusters page (default `auto`: clusters join right away). The hub reads the key at startup, so restart the hub Deployment after you change it.
- **A key is a password.** Every cluster that uses it can join. Keep it out of shared chats and public repos.
- **If a key leaks**, delete or replace it in the hub (or change the value in config and restart the hub), set the new key on every cluster that uses it, and restart Radar there.
- **Removed clusters stay out.** A cluster an owner removes does not come back by enrolling again, even with a valid key. An owner has to let it back in.

## Serving the hub under a path

To run the hub next to other apps on one host, put the path in `hub.publicURL`:

```yaml
hub:
  publicURL: https://example.com/hub
```

That is the only setting. A trailing slash is ignored, and each part of the path may use letters, digits, `-`, `_`, `.` and `~`. Everything the hub serves moves under the path:

| What | Address |
|---|---|
| Web app | `https://example.com/hub/` |
| Agent address (`cloud.url` in Radar) | `wss://example.com/hub/agent` |
| MCP | `https://example.com/hub/mcp` |
| OIDC callback to register at your identity provider | `https://example.com/hub/api/auth/oidc/callback` |

**With the chart's Ingress or HTTPRoute**, leave `ingress.hosts[].paths` and `httpRoute.rules` unset. The chart routes the path for you:

```yaml
ingress:
  enabled: true
  hosts:
    - host: example.com
```

**With your own Ingress, route or proxy**, send traffic to the web Service and follow these rules:

- Forward `/hub` and everything below it with the path unchanged. Do not strip or rewrite `/hub`: the hub expects it and answers 404 without it.
- Allow WebSocket upgrades on `/hub/agent`. Radar agents hold that connection open.
- With `auth.oidc.mcpOAuth.enabled`, also forward `/.well-known/oauth-protected-resource/hub` and `/.well-known/oauth-protected-resource/hub/mcp`. MCP clients that follow RFC 9728 look up the hub's sign-in details there, outside `/hub`.
- With `auth.oidc.mcpOAuth.server: hub` as well, also forward `/.well-known/oauth-authorization-server/hub/api/oauth` and `/.well-known/openid-configuration/hub/api/oauth`. MCP clients look up the hub's sign-in server there.

If you list `ingress.hosts[].paths` yourself, the chart renders them as written and adds nothing, so include a `Prefix` path for `/hub` and, for MCP sign-in, the `Exact` paths above.

## MCP clients signing in through the hub

By default, MCP clients such as Claude Code and Cursor sign in at your identity provider. To have them sign in through the hub's own sign-in instead:

```yaml
auth:
  oidc:
    mcpOAuth:
      enabled: true
      server: hub
```

People sign in to the hub with your identity provider as usual, and their MCP clients use that sign-in. There is nothing to register at the identity provider for MCP. It works when clusters use people's own tokens (`auth.oidc.clusterAccess: token`), including one audience per cluster. When a person's hub sign-in ends, their MCP clients stop working until they sign in to the hub again.

**Requirements.** radar-hub 1.18.1 or later and `auth.oidc.useRefreshToken: true` (the default). Not with `auth.oidc.googleGroups`. Leave `auth.oidc.mcpOAuth.scopes`, `audience`, `requiredScope` and `tokenExchange` empty: they apply only when MCP clients sign in at the identity provider. The chart refuses to render when any of these is wrong.

Apps served from the same host share one browser origin with the hub: a page of any of them can act in the hub as the person who has it open. Serve the hub under a path only next to apps you trust.

## Joining Cluster API clusters without a key

For a hub that runs on a Cluster API management cluster. Radar in each workload
cluster joins by presenting its own short-lived ServiceAccount token, so you
hand out no enrollment key. It is off by default.

How it works: Cluster API keeps each kubeadm cluster's ServiceAccount signing
keys in a Secret named `<cluster>-sa`, next to the Cluster object. A controller
that ships with the hub (`<fullname>-capi-keysync`) reads the public key from
each and lists them in one ConfigMap. The hub checks every joining token
against that list. The hub itself gets no Kubernetes permissions.

### Read this before you turn it on

- **The controller can read every Secret in the namespaces it watches.**
  Kubernetes cannot grant list and watch on some Secrets of a namespace only.
  Those namespaces also hold the admin kubeconfig of every workload cluster
  there. That is why the feature is off by default, the namespaces are listed
  explicitly, and the controller runs as its own ServiceAccount with no
  Service and none of the hub's credentials.
- **Anyone who can create or update Secrets, or create Cluster objects, in a
  watched namespace can make a cluster the hub accepts.** Being able to write
  a Secret is enough; reading one is not needed. Review who holds those rights
  before you add a namespace.
- **The ConfigMap decides which clusters the hub accepts.** It can be written
  by the controller and by anyone who can edit ConfigMaps in the hub's
  namespace.
- With `approval: auto` a new cluster joins without anyone approving it. Set
  `approval: manual` if an owner should approve each one on the Clusters page.

### Turn it on

1. Use radar-hub 1.18.1 or later. If `image.hub.tag` is set to an older
   version, the chart refuses to install.

2. Set the hub chart values. The namespaces must exist before you install,
   because the chart creates a Role in each one:

   ```yaml
   clusterAPIJoin:
     enabled: true
     namespaces:
       - clusters-prod
       - clusters-dev
   ```

   If the namespaces that hold clusters come and go, watch all of them
   instead. The controller can then read every Secret in the management
   cluster:

   ```yaml
   clusterAPIJoin:
     enabled: true
     allNamespaces: true
   ```

   Set exactly one of the two. The chart refuses to install with both or with
   neither.

3. Install Radar in each workload cluster to join with Radar's ServiceAccount
   token, and give it the hub's address. The chart can do this for you on
   every cluster, see
   [Installing Radar on the clusters](#installing-radar-on-the-clusters). To
   install it yourself, use these Radar values:

   ```yaml
   cloud:
     enabled: true
     hubURL: https://hub.example.com
     enrollment:
       serviceAccountToken:
         enabled: true
   ```

   Do not set an enrollment key or a cloud token alongside it.
   `cloud.hubURL` must be the hub's `hub.publicURL`, path included. The token
   is issued for its scheme and host only, without the path.
   Radar verifies the hub's TLS certificate, so a hub with a private or
   self-signed certificate needs `cloud.caBundle`.
   With `auth.oidc.clusterAccess: idp` also set `cloud.defaultRbac.create: false`,
   and with `token` set that and `auth.kubernetesCredentials: user-token`, as
   described under
   [Installing Radar on the clusters](#installing-radar-on-the-clusters).

4. Check the controller is ready. It reports ready after its first write of
   the ConfigMap:

   ```sh
   kubectl rollout status deploy/radar-hub-capi-keysync -n radar-hub
   ```

   A new cluster, or one whose signing key changed, reaches the hub within a
   few minutes. Until then Radar's join is refused and Radar retries.

### Installing Radar on the clusters

Without this, someone installs Radar on each workload cluster. With it, the
chart has the [Cluster API Add-on Provider for Helm](https://cluster-api-addon-provider-helm.sigs.k8s.io/)
install Radar on every cluster in the watched namespaces, including clusters
created later, already set up to join this hub.

You need:

- The add-on provider on the management cluster (`clusterctl init --addon helm`;
  some platforms ship it). The chart refuses to install without it.
- `clusterAPIJoin.namespaces`, or `allNamespaces: true` to cover every
  namespace that holds a Cluster, including ones created later.
- An `https` `hub.publicURL` that the workload clusters can reach.

```yaml
clusterAPIJoin:
  enabled: true
  namespaces:
    - clusters-prod
  radar:
    enabled: true
```

What happens: the chart creates one `HelmChartProxy` object in each watched
namespace. The provider installs the Radar chart from
`oci://ghcr.io/skyhook-io/charts` on each cluster there, as release `radar`
in namespace `radar`, with the hub's address and the
cluster token mode filled in. The hub accepts that ServiceAccount without you
listing it in `clusterAPIJoin.serviceAccounts`. Watch it per cluster:

```sh
kubectl get helmreleaseproxy -n clusters-prod
```

Only that ServiceAccount is accepted. It follows the install settings: change
the namespace, the release name or the ServiceAccount name in
`clusterAPIJoin.radar.values`, upgrade the hub, and the new one is accepted instead.
To accept another install too, list it in `clusterAPIJoin.serviceAccounts`.

**The hub's certificate.** Radar verifies it. With a publicly trusted
certificate there is nothing to set. With `web.tls.selfSigned` the chart
passes the certificate it holds, unless that is in `web.tls.existingSecret`.
When an Ingress, a Gateway or `web.tls.existingSecret` serves a private
certificate, the chart cannot read it: put the certificate or its CA in
`clusterAPIJoin.radar.caBundle`.

**Only some clusters.** By default every cluster in the watched namespaces
gets Radar. To choose, give a label selector on the Cluster objects:

```yaml
radar:
  clusterSelector:
    matchLabels:
      radar: "true"
```

Then `kubectl label cluster <name> radar=true` installs Radar on a cluster
and removing the label uninstalls it. To leave a few clusters out instead,
select with `matchExpressions`, e.g. `{key: radar, operator: NotIn, values: ["false"]}`.

**Where Radar is installed.** `clusterAPIJoin.radar.namespace` and
`clusterAPIJoin.radar.releaseName` set the namespace and release name on each
workload cluster. `namespace` defaults to `radar`.
`clusterAPIJoin.radar.namespaceFromCluster: true` installs Radar in the
namespace named like the Cluster object's namespace on the management cluster,
for platforms that keep a cluster's add-ons there. With `platform: nkp` Radar
always goes there, and the chart refuses both settings. See [NKP](#nkp).

**Versions.** `chart.version` is the Radar chart version on every selected
cluster. It defaults to 1.25.1. Radar 1.25.1 or later joins this way. To
upgrade Radar, change it and upgrade the hub release: the provider
upgrades every selected cluster at once, with nobody approving each one.

The hub's Clusters page offers no upgrade button for clusters that joined
through Cluster API join while `clusterAPIJoin.radar` is on, because this chart
controls their Radar version. It still says when a newer Radar exists. Radar on
those clusters is installed with `disableSelfUpgrade: true`, so it refuses an
upgrade request too.

A range instead of an exact version makes the provider follow new releases:

| `chart.version` | Installs |
| --- | --- |
| `1.25.1` | Exactly this version, until you change it. |
| `1.25.x` or `~1.25.1` | The newest 1.25 patch release. |
| `1.x` or `^1.25.1` | The newest 1.x release. |

With a range, the provider upgrades every selected cluster on its own once a
matching release is out, all in the same round. It looks for new releases on
its own schedule (its `--sync-period`), so this may take several minutes after
the release. Nothing asks you first and there is no pause between clusters;
use an exact version when you want to choose the moment.

**Cluster access.** Radar gets the access settings that match
`auth.oidc.clusterAccess`, the same ones the hub's connect page gives a new
cluster:

| `auth.oidc.clusterAccess` | The chart sets | Who decides what a person can do |
| --- | --- | --- |
| `roles` (or empty) | nothing | Radar's bindings for the hub roles, and Radar acts as the person |
| `idp` | `cloud.defaultRbac.create: false` | your bindings for the `radar:idp:<group>` groups |
| `token` | `cloud.defaultRbac.create: false`, `auth.kubernetesCredentials: user-token` | your RBAC on the person's own Kubernetes username and groups |

Under `token`, the chart refuses `clusterAPIJoin.radar.values` that set
`auth.kubernetesCredentials` to anything but `user-token`, or
`cloud.defaultRbac.create` to anything but `false`: the hub refuses a cluster
whose Radar impersonates, and Radar refuses the hub-role bindings in this mode.
Under `roles` and `idp` it refuses `auth.kubernetesCredentials: user-token`,
because the hub sends people's tokens only in token mode. If people's calls
must go through a proxy in front of the API server, add its address and CA as
`auth.userTokenServer` in `clusterAPIJoin.radar.values`; the chart cannot know
them, except with `platform: nkp`, where it points Radar at each cluster's
kube-oidc-proxy.

**Extra Radar values.** `clusterAPIJoin.radar.values` is merged over what the chart
fills in (`cloud.enabled`, `cloud.hubURL`,
`cloud.enrollment.serviceAccountToken.enabled`, `cloud.caBundle`, the
cluster access settings above, and
`disableSelfUpgrade: true` so Radar never upgrades itself). The hub
names each cluster after its Cluster object, so the chart refuses
`cloud.clusterName`, `cloud.clusterNamePrefix` and `cloud.clusterNameSuffix`
here. The provider fills
in Go templates in these values for each cluster, from the Cluster object
(`.Cluster`), its control plane (`.ControlPlane`) and its infrastructure
object (`.InfraCluster`):

```yaml
radar:
  values:
    podLabels:
      cluster-namespace: "{{ .Cluster.metadata.namespace }}"
    podAnnotations:
      example.com/owner: team-{{ index .Cluster.metadata.labels "team" }}
```

Write them in a values file, and quote a value that starts with `{{`. Helm
leaves them as written. `--set` on the command line splits on the commas and
braces. The namespace, the release name and the chart version are not
templated by the provider.

**Private or mirrored registries.** Point `chart.repoURL` (and `chart.name`)
at your copy of the chart; `oci://` and `https://` work, plain `http://` does
not. For a registry that needs a login, create a Secret with the credentials
in **each watched namespace** (with `allNamespaces`, each namespace that holds
a Cluster) and name it in `chart.credentialsSecret`
(`chart.credentialsSecretKey` if the key is not `config.json`; OCI only):

```sh
kubectl create secret generic radar-chart-registry -n clusters-prod \
  --from-file=config.json=$HOME/.docker/config.json
```

For a registry with a private certificate, name a Secret with the CA under
`ca.crt` in `chart.caSecret`. Radar's image is a Radar value: set
`image.repository` and `imagePullSecrets` in `clusterAPIJoin.radar.values`.

**Removing Radar.** Radar is uninstalled from a cluster when:

- you set `clusterAPIJoin.radar.enabled: false` and upgrade, or uninstall the hub
  release: every cluster;
- you take a namespace out of `clusterAPIJoin.namespaces`: the clusters there;
- a cluster stops matching the selector.

The namespace Radar was in is left behind. The cluster stays listed in the
hub as disconnected until an owner removes it. With `clusterAPIJoin.radar` off and
nothing listed in `clusterAPIJoin.serviceAccounts`, the hub accepts
`radar/radar` again. Deleting a Cluster object
needs nothing from you.

Changing `clusterAPIJoin.radar.namespace`, `releaseName`, `chart.repoURL` or
`chart.name` uninstalls Radar and installs it again under the new one.

### Settings

| Value | Default | What it does |
| --- | --- | --- |
| `clusterAPIJoin.namespaces` | `[]` | Namespaces that hold the Cluster objects. |
| `clusterAPIJoin.allNamespaces` | `false` | Watch every namespace through a ClusterRole. |
| `clusterAPIJoin.serviceAccounts` | `[]` | Extra ServiceAccounts Radar runs as in the workload clusters, as `<namespace>/<serviceaccount>`. Only accepted ServiceAccounts' tokens join. Left empty: what `clusterAPIJoin.radar` installs when it is on, `radar/radar` (the Radar chart's default install) when it is off. No wildcards, and never a ServiceAccount named `default`. If you install Radar yourself under another namespace or name, list it here. |
| `clusterAPIJoin.issuers` | `[]` | Token issuers the hub accepts. Empty keeps the hub's default, `https://kubernetes.default.svc.cluster.local`, which kubeadm clusters use. |
| `clusterAPIJoin.organization` | `""` | Id of the organization these clusters join. Required only on a hub with several organizations. |
| `clusterAPIJoin.approval` | `auto` | `auto`: a new cluster joins right away. `manual`: an owner approves each one. |
| `clusterAPIJoin.trustByDefault` | `false` | Whether a cluster that joins this way starts out trusted. |
| `platform` | `""` | Top-level value. `nkp` on a hub that runs on an NKP management cluster. See [NKP](#nkp). |
| `clusterAPIJoin.tokenAudience.*` | off | Gives each cluster its own sign-in token. See below. |
| `clusterAPIJoin.radar.*` | off | Installs Radar on the clusters. See [Installing Radar on the clusters](#installing-radar-on-the-clusters). |
| `clusterAPIJoin.controller.*` | | Resources, pod annotations, node selector, tolerations and affinity of the controller pod. |
| `clusterAPIJoin.networkPolicy.*` | on | See below. |

### A sign-in token for each cluster

Use this when people open clusters with their own sign-in
(`auth.oidc.clusterAccess: token`) and each cluster's API server trusts a
different OIDC client ID. The controller reads each cluster's client ID, its
token audience, from the management cluster. The hub then gets each such
cluster its own ID token with that audience. You do not list the clusters in
`auth.oidc.clusterAudiences`, and a new cluster needs no hub restart.

Tell the controller where the audience is. Set one or more of these three
places; for each cluster the controller takes the first that has a value, in
this order. On NKP, set `platform: nkp` instead, see [NKP](#nkp).

```yaml
clusterAPIJoin:
  enabled: true
  namespaces: [clusters-prod]
  tokenAudience:
    # 1. An annotation on the Cluster object.
    clusterAnnotation: fleet.example.com/oidc-client-id
    # 2. A label on the Cluster object.
    clusterLabel: fleet.example.com/oidc-client
    # 3. A field of another object with the same namespace and name as the
    #    Cluster.
    fromObject:
      group: fleet.example.com
      resource: fleetclusters
      fieldPath: status.oidcClient.name
```

| Value | Default | What it does |
| --- | --- | --- |
| `tokenAudience.clusterAnnotation` | `""` | Annotation key on the Cluster object whose value is the audience. |
| `tokenAudience.clusterLabel` | `""` | Label key on the Cluster object whose value is the audience. |
| `tokenAudience.fromObject.group` | `""` | API group of the other object. Empty is the core group. |
| `tokenAudience.fromObject.version` | `""` | Its API version. Empty uses the version the API server prefers. |
| `tokenAudience.fromObject.resource` | `""` | Its plural, lower-case resource name. Needs `fieldPath`. |
| `tokenAudience.fromObject.fieldPath` | `""` | Dot path to a string field, such as `status.oidcClient.name`. Field names only, no list indexes. |
| `tokenAudience.prefix`, `tokenAudience.suffix` | `""` | Text put before and after the value read. With `prefix: oidc-client-`, the value `east-1` becomes the audience `oidc-client-east-1`. |
| `tokenAudience.scopes` | `[]` | Scopes the hub requests to get a cluster's token. Each must contain `{audience}`, which is replaced with the cluster's audience. Empty uses the scope Dex expects, `audience:server:client_id:{audience}`. 8 at most, and each at most 512 characters with the audience in it; a cluster whose scope comes out longer gets no audience. |

With `fromObject.resource` set, the controller also gets `get`, `list` and
`watch` on that one resource in that one API group, in the namespaces it
watches. The annotation and the label need no extra permission.

**Who you trust.** Whoever can write the annotation, the label or the other
object in a watched namespace decides which audience that cluster's tokens
carry. Prefer a field that a platform controller writes over one that people
edit by hand. Set up your identity provider so the hub's client can request
the audiences of cluster clients and no others. In Dex, list the hub's
`clientID` in `trustedPeers` of each cluster's client only. The controller
can add it for you, see
[Adding the hub to each cluster's trusted peers](#adding-the-hub-to-each-clusters-trusted-peers).

**Requirements.** `auth.oidc.clusterAccess: token` with
`auth.oidc.clusterToken: id_token` (the default), no
`auth.oidc.mcpOAuth.tokenExchange`, and radar-hub 1.18.1 or later. The chart
refuses all four when they are wrong.

**To turn it on**, set the values and run `helm upgrade`. Then:

- People who are already signed in sign out and in again once to open a
  cluster that got its audience after they signed in.
- A cluster with no value in any of the places gets no token, so people can't
  open it from the hub. Set the annotation, the label or the field for that
  cluster.
- `auth.oidc.clusterAudiences` still works. A cluster listed there keeps that
  entry, whatever the controller reads for it.
- A cluster that joined with an enrollment key has no audience from the
  controller. List it in `auth.oidc.clusterAudiences`, or the hub sends it no
  sign-in tokens once this is on.
- Two clusters with the same audience both get no token until one changes.
  The controller's log and the hub's log name them.
- Sign-in asks the identity provider for one scope per cluster, all in one
  URL. With a few hundred clusters that URL can pass the limit of a proxy in
  front of the identity provider.

### Adding the hub to each cluster's trusted peers

Optional. An identity provider such as Dex gives the hub a cluster's token
only when that cluster's client lists the hub's client as a trusted peer.
Without this setting an admin adds the hub's client to every cluster's client
by hand. With it the controller does that:

```yaml
clusterAPIJoin:
  tokenAudience:
    fromObject:                # where the audience is read, as above
      group: fleet.example.com
      resource: fleetclusters
      fieldPath: status.oidcClient.name
    trustedPeer:
      group: idp.example.com   # the resource that holds each cluster's client
      resource: oidcclients
      namespace: idp           # the one namespace those objects are in
      fieldPath: spec.trustedPeers
      # value: ""              # empty: auth.oidc.clientID
```

For each cluster that has an audience, the controller finds the object in
`namespace` whose name is the value it read for that cluster, before `prefix`
and `suffix`, and adds `value` to the list at `fieldPath`.

It works only with `fromObject`, and with `clusterAnnotation` and
`clusterLabel` both empty. The chart refuses any other mix, because anyone
who can edit a Cluster object can set an annotation or a label on it.

| Value | Default | What it does |
| --- | --- | --- |
| `tokenAudience.trustedPeer.group` | `""` | API group of the objects to change. Empty is the core group. |
| `tokenAudience.trustedPeer.version` | `""` | Their API version. Empty uses the version the API server prefers. |
| `tokenAudience.trustedPeer.resource` | `""` | Their plural, lower-case resource name. Setting it turns this on. |
| `tokenAudience.trustedPeer.namespace` | `""` | The one namespace that holds them. Required. |
| `tokenAudience.trustedPeer.fieldPath` | `""` | Dot path to a list of strings, such as `spec.trustedPeers`. Required. |
| `tokenAudience.trustedPeer.value` | `""` | The entry to add. Empty uses `auth.oidc.clientID`. Set it when the identity provider knows the hub's client under another ID. |

**This edits objects that another system owns.** What the controller does and
does not do:

- It adds one entry to one list. It never removes or reorders other entries
  and never changes another field.
- If the owner writes the list back without the entry, the controller adds it
  again.
- It does not create the list. An object with no such field, a field that is
  not a list of strings, or no object with that name is left alone and
  logged once as `the trusted peer is not added for a cluster`. The cluster's
  audience is still published. Add the entry by hand for that cluster, or fix
  the object; the controller picks it up with no restart.
- It never removes the entry: not when a cluster is deleted, not when this
  setting is turned off, not on `helm uninstall`. To remove it, edit the
  list on each object, for example
  `kubectl -n idp edit oidcclients <name>`.
- It logs `added the trusted peer to a cluster's object` with the object's
  name for every change.

The controller gets `get`, `list`, `watch` and `patch` on that one resource in
that one namespace, through a Role and RoleBinding there. RBAC can't limit
this to some object names, so the controller can patch every object of that
resource in that namespace.

**Who you trust, again.** With this on, anyone who can write the `fromObject`
field can make the hub a trusted peer of any client object in
`trustedPeer.namespace`, and the hub then sends that client's tokens to the
cluster. To keep that narrow:

- Read a field only a platform controller writes, such as a status field on a
  resource whose status only that controller can update. A `spec` field that
  people edit gives each of them this power.
- Keep only cluster clients in `trustedPeer.namespace`. The controller can't
  tell a cluster's client from any other object there.

### NKP

On a hub that runs on an NKP management cluster, set the top-level value
`platform: nkp`. It needs radar-hub 1.18.2 or later, and Cluster API join
watching every namespace; the chart refuses `clusterAPIJoin.namespaces` next
to it. Without `clusterAPIJoin.enabled: true` it has no effect, and the
install notes say so.

```yaml
platform: nkp
clusterAPIJoin:
  enabled: true
  allNamespaces: true
  trustByDefault: true
  radar:
    enabled: true
    releaseName: radar-agent
```

Radar is installed on each cluster in the namespace named like its Cluster
object's namespace, the cluster's workspace namespace on standard NKP. Leave
`clusterAPIJoin.radar.namespace` unset; the chart refuses it.

An account you list yourself in `clusterAPIJoin.serviceAccounts` is accepted
for every cluster. List one only in a namespace where workspace users can't
run pods.

**Opening clusters with your NKP sign-in.** Add
`auth.oidc.clusterAccess: token`. People then open each cluster as
themselves, and what they can do there follows their NKP access. Leave
`clusterAPIJoin.tokenAudience` empty; the chart refuses it next to
`platform: nkp`. The other token-mode requirements above apply.

The hub can run in any namespace. Its own Dex client
(`clients.dex.mesosphere.io`) has to be in `kommander`, because NKP's Dex
ignores clients elsewhere. With `auth.oidc.clientSecretGenerate`, the chart
writes the generated Secret to `kommander` too, for that client to use.

What this changes on the management cluster:

- The hub's controller adds `auth.oidc.clientID` to `spec.trustedPeers` of
  each cluster's Dex client (`clients.dex.mesosphere.io` in `kommander`), and
  of `dex-dka-client-kube-apiserver` for the management cluster, which NKP's
  own sign-in also uses. It only adds that entry, and adds it again if NKP
  writes the list back without it. Uninstalling the hub leaves the entries in
  place; remove them with
  `kubectl -n kommander edit clients.dex.mesosphere.io <name>`.
- The controller may read `kommanderclusters` in every namespace and patch
  Dex clients in `kommander`. A ValidatingAdmissionPolicy the chart installs
  (`<fullname>-capi-keysync-trusted-peer`) holds it to adding that one entry.
  The policy needs Kubernetes 1.30 or later (NKP 2.18 and later run 1.35 or
  later); the chart refuses to install on a cluster without it.
- Radar on each cluster sends people's calls to that cluster's
  kube-oidc-proxy, `https://kube-oidc-proxy.<cluster namespace>.svc:443`, and
  trusts the CA in the Secret `kube-oidc-proxy-server-tls` there. For a CA of
  your own, set `caBundle`, `caBundleExistingConfigMap` or
  `caBundleExistingSecret` under
  `clusterAPIJoin.radar.values.auth.userTokenServer`.

If a cluster joins but people can't open it with their own sign-in, the
controller's log names the reason
(`kubectl logs deploy/<fullname>-capi-keysync`):

- The cluster has no `KommanderCluster`, or its Dex client doesn't exist yet.
  NKP makes both for the clusters it manages.
- Its Dex client has no `spec.trustedPeers` list (reason `no_field`). The
  controller never creates the list: add it, holding `auth.oidc.clientID`.
- Its Dex client is not the one NKP made for that cluster, or two
  `KommanderCluster` objects name the same client. The hub gives neither
  cluster access until NKP's objects are back as NKP made them.

**Not supported:** a management cluster whose Cluster object is in another
namespace than its `KommanderCluster`, for example `default` and `kommander`.
Radar is installed in the Cluster's namespace, where NKP has no
kube-oidc-proxy. Radar's pod may not start there (`kubectl describe pod`
shows a `FailedMount` event for `kube-oidc-proxy-server-tls`), or the cluster
shows on the hub but can't be opened with your own sign-in. The controller
logs `this cluster's KommanderCluster is in another namespace than its
Cluster object`.

### What the chart creates

In the release namespace: the controller Deployment and ServiceAccount
`<fullname>-capi-keysync`, a Role and RoleBinding for the controller, and a
NetworkPolicy. The Role lets the controller create ConfigMaps, read and write
only `<fullname>-cluster-api-join`, and read only its own Deployment.
Kubernetes cannot limit creating to one name. In each watched namespace: a
Role and RoleBinding that let the controller `get`, `list` and `watch` Secrets
and Cluster API `clusters`, and the resource named in
`tokenAudience.fromObject` when one is set, and with `clusterAPIJoin.radar` one `HelmChartProxy`. With `allNamespaces` that is one ClusterRole and
ClusterRoleBinding instead, and the `HelmChartProxy` objects are created by
the controller, not the chart: the ClusterRole also lets it create, update
and delete `HelmChartProxy` objects in every namespace, and the chart adds a
ConfigMap `<fullname>-install-radar` that the controller builds them from.
The controller only changes or deletes the ones it created, and uninstalling
the chart deletes them. With `tokenAudience.trustedPeer` set: one more
Role and RoleBinding, in that namespace, for `get`, `list`, `watch` and
`patch` on that resource. On NKP in token mode: the ClusterRole also reads
`kommanderclusters`, and there is one more Role and
RoleBinding, in `kommander`, for `get`, `list`, `watch` and `patch` on
`clients.dex.mesosphere.io`, and a ValidatingAdmissionPolicy and binding that
narrow that patch (see [NKP](#nkp)).

The controller runs as one replica. Running two is not supported.

### The ConfigMap, upgrades and GitOps

The controller creates the ConfigMap `<fullname>-cluster-api-join` itself. It
is not part of the release, so `helm upgrade` and Argo CD or Flux syncs leave
it alone, and you need no ignore rule for it. Uninstalling the release, or
setting `clusterAPIJoin.enabled=false`, deletes it.

Right after the first install the hub refuses these joins for a minute or two,
until the controller's first list reaches it. Radar retries. If someone
deletes the ConfigMap, the controller writes it again within seconds, and the
hub picks up the new copy within a minute or two.

### Network policy

`clusterAPIJoin.networkPolicy.enabled` (default `true`) puts a NetworkPolicy
on the controller pod: nothing in except its health port, nothing out except
DNS and TCP to the API server ports in `apiServerPorts` (default 443 and
6443).

- It only has an effect on a CNI that enforces NetworkPolicy.
- With `apiServerCIDRs` empty it limits ports, not destinations: the pod can
  reach any address on those ports. To limit destinations too, list the API
  server's addresses, for example `["10.0.0.10/32"]`.

### When a cluster does not show up

A new cluster, or one whose signing key changed, takes a few minutes to reach
the hub. Radar keeps trying on its own. If it still has not shown up, check
these in order:

1. The controller is ready:

   ```sh
   kubectl rollout status deploy/radar-hub-capi-keysync -n radar-hub
   ```

2. The controller's log names each cluster it leaves out, and why:

   ```sh
   kubectl logs deploy/radar-hub-capi-keysync -n radar-hub
   ```

   The common reasons: the signing key Secret has no matching Cluster object;
   two clusters share one signing key, so neither can join until each has its
   own; or the Secret was left behind by an earlier Cluster with the same name,
   so delete the old Secret.

3. The cluster's namespace is in `clusterAPIJoin.namespaces`, or
   `allNamespaces` is on.

4. With `approval: manual`, the cluster is waiting on the Clusters page for an
   owner to approve it.

5. Radar runs in the workload cluster with
   `cloud.enrollment.serviceAccountToken.enabled`. If the hub refuses it,
   Radar's log says why. See the next section.

### When a cluster is refused

The hub tells Radar why it refused, and Radar writes that to its log in the
workload cluster. The page at Radar's own address shows it too.

```sh
kubectl -n radar logs deploy/radar
```

| Reason in Radar's log | What to do |
| --- | --- |
| The hub does not know this cluster's signing key | The cluster is not in a watched namespace, or has not reached the hub yet. See the section above. |
| The hub does not have its list of Cluster API clusters, or the list is out of date | Check that the controller is running, as in the section above. |
| The token is not for this hub's address | Set Radar's `cloud.hubURL` to the hub's `hub.publicURL`. |
| Radar runs as a ServiceAccount the hub does not accept | Add it to `clusterAPIJoin.serviceAccounts`, or install Radar as `radar` in the namespace `radar`. |
| The tokens are issued by an issuer the hub does not accept | Add that issuer to `clusterAPIJoin.issuers`. |
| The hub already has a cluster with this identity that joined another way | That Radar joined with an enrollment key before. Remove the cluster on the Clusters page and let it back in, as below. It then joins as a new cluster. |
| The hub has several organizations and does not say which one | Set `clusterAPIJoin.organization` to the organization's ID. |
| The token has expired, or is dated ahead of the hub's clock | Check the clocks of the workload cluster and of the hub. |
| The hub does not offer Cluster API join | Set `clusterAPIJoin.enabled`, and use radar-hub 1.18.1 or later. |
| The cluster is waiting for an owner to approve it | An owner approves it on the Clusters page. |

### Remove a cluster and let it back in

An owner removes a cluster on the Clusters page. It is disconnected at once and
stays out until an owner lets it back in under Settings > Enrollment keys >
Removed clusters.

After it is let back in, Radar joins again by itself. This may take several
minutes. To bring it back now, wait a minute after letting it back in, then
restart Radar's pod:

```sh
kubectl -n radar rollout restart deploy/radar
```

It comes back as a new entry on the Clusters page. If it was trusted, mark it
trusted again.

Removing keeps out that one Radar install. Radar installed again in the same
cluster under another Helm release name joins as a new cluster, and with
`approval: auto` nobody is asked. To keep a cluster out for good, uninstall
Radar there, delete its Cluster object, or set `approval: manual` and reject it
when it asks.

### Turn it off

Set `clusterAPIJoin.enabled=false` and upgrade. The hub stops accepting Cluster
API joins, and the chart removes the controller, its permissions and the
ConfigMap. Clusters that already joined stay connected until their Radar
restarts; after that the hub refuses them. To disconnect one now, remove it on
the Clusters page.

## Secrets the chart generates

You can install the chart without typing any secret. Two secrets can be generated for you:

- **Cookie password.** Leave `hub.cookiePassword` and `hub.cookiePasswordExistingSecret` empty. The chart generates a 48-character password into the Secret `<fullname>-config`, key `cookie-password`.
- **OIDC client secret.** Set `auth.oidc.clientSecretGenerate=true` and leave `auth.oidc.clientSecret` and `auth.oidc.clientSecretExistingSecret` empty. The chart generates a 48-character secret into the Secret `<fullname>-oidc-client`, key `client-secret`. Register this client with your identity provider using that Secret and key. Needs `auth.oidc.issuer`. The chart refuses to render if you also set `clientSecret` or `clientSecretExistingSecret`.

Both are generated once and reused on every `helm upgrade`. A new cookie password signs everyone out, and a new client secret stops SSO sign-in until the identity provider has it too. To replace one on purpose, delete its Secret key and run `helm upgrade`.

Argo CD and `helm template` render the chart without reading the cluster, so the chart can't see the value it generated before and makes a new one on every sync. There, set the values yourself or keep them in a Secret you manage.

## Database

The hub keeps everything in Postgres. Pick one:

| | Set | Use it for |
|---|---|---|
| Bundled | nothing, it is the default | trying the hub out: one pod, no standby |
| CloudNativePG | `postgres.cnpg.enabled` | production inside the cluster: standbys that take over when a node goes down |
| Your own | `postgres.external` | production on a managed database (RDS, Cloud SQL, Neon) or a Postgres you already run |

None of them backs up your data by itself. See
[Back up and restore](#back-up-and-restore) for CloudNativePG.

### CloudNativePG

The [CloudNativePG operator](https://cloudnative-pg.io/docs/current/installation_upgrade)
must already be in the cluster. The chart doesn't install it, because a cluster
can have only one. Then:

```yaml
postgres:
  bundled:
    enabled: false
  cnpg:
    enabled: true
    instances: 3
    storage:
      size: 50Gi
```

This creates a CloudNativePG cluster named `<fullname>-db`, for example
`radar-hub-db`. To see it:

```sh
kubectl -n <namespace> get clusters.postgresql.cnpg.io
```

If you already created a CloudNativePG cluster yourself, set
`postgres.external.cnpgCluster` to its name instead.

- **Nodes and disk.** Each instance has its own full copy of the data, so 3
  instances of 50Gi use 150Gi. Have at least as many nodes as instances.
  Kubernetes then puts each on its own node when there is room.
- **When a node goes down**, a standby takes over and the hub reconnects by
  itself, usually within a minute. Run the CloudNativePG operator with two
  replicas (`replicaCount: 2` in its chart). With one, a node that takes both the
  operator and the primary down stops the hub for 5 to 10 minutes. Changes saved in the last moment before a crash can be lost. To rule
  that out, at the cost of slower writes, make every write wait for a standby:

  ```yaml
  postgres:
    cnpg:
      extraSpec:
        postgresql:
          synchronous:
            method: any
            number: 1
  ```

- **Growing the disks.** Raise `postgres.cnpg.storage.size` and run
  `helm upgrade`. You need a storage class with `allowVolumeExpansion: true`,
  otherwise the chart refuses the upgrade. Argo CD can't make that check, so look
  yourself first with `kubectl get storageclass`: if the disks stay small, the
  hub's history can fill them. A disk can't shrink.
- **A standby that was down for long** may never catch up, because the primary
  keeps only so much of its log for it: a tenth of the disk, or 512MB if that is
  more. The cluster still shows that standby as ready. After a long outage, check
  that every standby is listed as `streaming`:

  ```sh
  kubectl -n <namespace> get clusters.postgresql.cnpg.io    # shows the primary
  kubectl -n <namespace> exec <primary> -c postgres -- \
    psql -c 'select application_name, state from pg_stat_replication'
  ```

  If one is missing, delete its disk and pod, and CloudNativePG makes a new one:

  ```sh
  kubectl -n <namespace> delete pvc/<standby> pod/<standby>
  ```

- **Postgres versions.** The chart sets the version, so upgrading the operator
  doesn't change it. Moving to a new major version is your choice: back up, then
  set `postgres.cnpg.image` to an image of that version. The hub is down while
  the database upgrades. If you back up as shown
  [below](#back-up-and-restore), give the plugin a new `serverName` in the same
  upgrade, and take a new backup after it.
- **Anything else** in the
  [Cluster spec](https://cloudnative-pg.io/docs/current/cloudnative-pg.v1#clusterspec),
  such as affinity or Postgres parameters, goes in `postgres.cnpg.extraSpec`.

Uninstalling the chart, or turning `postgres.cnpg` off, keeps the database
running with its data, and installing again under the same release name uses it.
This holds for Helm, Argo CD and Flux. Deleting the namespace deletes the
database. To delete only the database and all its data:

```sh
kubectl -n <namespace> delete clusters.postgresql.cnpg.io <fullname>-db
```

### Move from the bundled database

Turning `postgres.cnpg` on starts an empty database, so copy the data over. The
hub is down while you do it. The commands assume the release and its namespace
are both `radar-hub`.

1. Stop the hub and save its data to a file:

   ```sh
   kubectl -n radar-hub scale deploy/radar-hub-hub --replicas=0
   kubectl -n radar-hub wait pod -l app.kubernetes.io/component=hub --for=delete
   kubectl -n radar-hub exec radar-hub-postgres-0 -- \
     pg_dump -U radar_hub -Fc radar_hub > radar-hub.dump
   ```

2. Create the new database, with the hub still stopped. Set these in your values
   and run `helm upgrade`:

   ```yaml
   hub:
     replicas: 0
   postgres:
     bundled:
       enabled: false
     cnpg:
       enabled: true
   ```

3. When the database is ready, load the file into it:

   ```sh
   kubectl -n radar-hub wait clusters.postgresql.cnpg.io/radar-hub-db \
     --for=condition=Ready --timeout=10m
   primary=$(kubectl -n radar-hub get pod -o name \
     -l cnpg.io/cluster=radar-hub-db,cnpg.io/instanceRole=primary)
   kubectl -n radar-hub exec -i "$primary" -c postgres -- \
     pg_restore -d radar_hub --no-owner --role=radar_hub --exit-on-error < radar-hub.dump
   ```

4. Set `hub.replicas` back to `1` and run `helm upgrade` again. Sign in and check
   your clusters.

The old disk (`data-radar-hub-postgres-0`) still has the data until you delete
it. To go back, swap the two `enabled` settings and run `helm upgrade`. Changes
made after the move stay behind.

With Argo CD or Flux, change the values in Git and sync three times instead:

1. Set only `hub.replicas: 0`. When the hub is gone, run the `pg_dump` command.
2. Turn `postgres.bundled` off and `postgres.cnpg` on, and do step 3.
3. Set `hub.replicas` back to `1`.

### Back up and restore

CloudNativePG backs up through plugins you choose. This example uses its
[Barman Cloud plugin](https://cloudnative-pg.io/plugin-barman-cloud/docs/installation/),
which needs cert-manager, and an S3 bucket. Create the bucket's settings, with
the credentials in a Secret:

```yaml
apiVersion: barmancloud.cnpg.io/v1
kind: ObjectStore
metadata:
  name: radar-hub-backup
  namespace: radar-hub
spec:
  retentionPolicy: 30d
  configuration:
    destinationPath: s3://<bucket>/radar-hub
    s3Credentials:
      accessKeyId: {name: radar-hub-backup, key: ACCESS_KEY_ID}
      secretAccessKey: {name: radar-hub-backup, key: SECRET_ACCESS_KEY}
```

Turn it on in the chart's values:

```yaml
postgres:
  cnpg:
    extraSpec:
      plugins:
        - name: barman-cloud.cloudnative-pg.io
          isWALArchiver: true
          parameters:
            barmanObjectName: radar-hub-backup
```

And back up every night. Create this again after a restore:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: ScheduledBackup
metadata:
  name: radar-hub-db
  namespace: radar-hub
spec:
  schedule: "0 0 2 * * *"
  immediate: true
  cluster:
    name: radar-hub-db
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
```

Watch the backups. If they stop working, Postgres keeps its log until they work
again, and that can fill the disk:

```sh
kubectl -n radar-hub get backups.postgresql.cnpg.io
```

Also keep a copy of these Secrets outside the cluster. A backup of the database
doesn't have them, and without the integrations key the hub can't read the
integrations saved in it:

- `<fullname>-config`, which holds what the chart generated or you set in values
- `<fullname>-oidc-client`, if you use `auth.oidc.clientSecretGenerate`
- `<fullname>-web-tls`, if you use `web.tls.selfSigned`: your clusters trust that
  certificate
- any Secret you named in an `existingSecret` value

These steps are for a hub you installed with `helm`. A restore always creates a
new database, so do it in a new namespace. The old database, if you still have
it, stays as it is until you have checked the restored one.

1. In the new namespace, create the Secrets you kept, and the `ObjectStore` and
   its Secret from above.
2. Helm refuses a Secret that belongs to a release in another namespace. Change
   that on each of the `<fullname>-` Secrets:

   ```sh
   kubectl -n <new-namespace> annotate secret <fullname>-config --overwrite \
     meta.helm.sh/release-namespace=<new-namespace>
   ```

3. Install the chart there under the same release name, with your values and the
   ones below. If the old hub is still installed, turn off `ingress.enabled`,
   `clusterAPIJoin.enabled` and `clusterAPIJoin.radar.enabled` for now, because
   only one hub can have the address and the cluster-wide permissions.
4. Check the data, for example with `kubectl port-forward` and the break-glass
   admin.
5. Uninstall the old hub, which keeps its database. Then turn the settings from
   step 3 back on and run `helm upgrade` on the new one. Keep the values below for
   good, or the new database writes its backups over the old one's.

These values make the backup the source of the new database. `serverName` names
the folder in the bucket. The restored database must write its own backups to a
new one:

```yaml
postgres:
  cnpg:
    extraSpec:
      bootstrap:
        recovery:
          source: backup
      externalClusters:
        - name: backup
          plugin:
            name: barman-cloud.cloudnative-pg.io
            parameters:
              barmanObjectName: radar-hub-backup
              serverName: radar-hub-db
      plugins:
        - name: barman-cloud.cloudnative-pg.io
          isWALArchiver: true
          parameters:
            barmanObjectName: radar-hub-backup
            serverName: radar-hub-db-restored
```

This brings back everything up to the last change that was backed up. To undo a
mistake, such as deleted data, stop just before it. Use a time after a completed
backup:

```yaml
        recovery:
          source: backup
          recoveryTarget:
            targetTime: "2026-01-31 14:05:00+00"
```

## Bundled Postgres version

A new install runs Postgres 18. An existing database stays on the major version
it was created on when you upgrade the chart, because one major version can't
open a database created on another. Charts up to 1.19.0 created it on 17.
Updates within a major version, such as 18.1 to 18.2, need nothing from you.

If you set `postgres.bundled.image` yourself, use an image of the same major
version. The upgrade refuses a different one before it changes anything.

Argo CD and `helm template` render the chart without reading the cluster, so the
chart can't see which version you have. There, if you installed chart 1.19.0 or
older, set the version before you upgrade:

```yaml
postgres:
  bundled:
    image: postgres:17-alpine
```

If the Postgres pod's log says `database files are incompatible with server`,
your data is still there. Set the image to the version that created it, such as
`postgres:17-alpine`, sync again, then delete the Postgres pod so it starts on
that version:

```sh
kubectl -n <namespace> delete pod -l app.kubernetes.io/component=postgres
```

The chart doesn't move a database to a new major version. If you moved the data
yourself, record the new version, then upgrade the chart with
`postgres.bundled.image` empty or set to that version. The Secret's name ends
with `-postgres`:

```sh
kubectl -n <namespace> annotate secret <name> --overwrite \
  radar-hub.skyhook.io/postgres-major=18
```

## Self-signed certificate

With `web.tls.selfSigned=true`, or whenever the web pod keeps its https listener for a Radar agent in the same cluster (`web.tls.inCluster`, a localhost `hub.publicURL`, or `localCluster`), the chart creates a Secret named `<fullname>-web-tls` (`radar-hub-web-tls` for a release named `radar-hub`; `<fullname>` is the release name if it contains `radar-hub`, else `<release>-radar-hub`, or `fullnameOverride` if set) holding a self-signed certificate for the host in `hub.publicURL`. The chart makes it once and reuses that Secret on every upgrade, so the certificate stays the same and clusters that trust it keep working. The chart marks the Secret `helm.sh/resource-policy: keep`, so `helm uninstall` leaves it in place. To replace it, delete the Secret and restart the web pods, then run `helm upgrade`:

```sh
kubectl delete secret <fullname>-web-tls -n <namespace>
helm upgrade ...
kubectl rollout restart deployment/<fullname>-web -n <namespace>
```

 Clusters that trusted the old certificate need to trust the new one.

With `web.tls.selfSigned=true`, the cluster install steps show the hub's certificate (public part only) so clusters trust it. If you use Argo CD with the chart-generated certificate, supply your own (values or Secret, below): otherwise the steps can show a certificate the hub isn't serving.

**Your own certificate.** Two ways to give the web pod a certificate you made. If both are set, `web.tls.existingSecret` wins over the values.

*Option 1: values.* Set `web.tls.certificate` and `web.tls.privateKey` to PEM text (both are required together). The chart stores them in the Secret `<fullname>-web-tls`.

```yaml
web:
  tls:
    certificate: |
      -----BEGIN CERTIFICATE-----
      ...
    privateKey: |
      -----BEGIN PRIVATE KEY-----
      ...
```

*Option 2: a Secret you create.* On GitOps (Argo CD, Flux), keep the private key out of Git and use this one. Argo CD renders the chart without looking at the cluster, so the chart cannot see its own Secret and would make a new certificate on every sync. Create the Secret yourself and point the chart at it. The chart then renders no certificate Secret and mounts yours. The certificate must name the host in `hub.publicURL`. For a DNS host (for an IP host use `IP:` instead of `DNS:`):

```sh
HOST=radar.example.com
NS=radar-hub

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout tls.key -out tls.crt -subj "/CN=$HOST" \
  -addext "subjectAltName=DNS:$HOST"

kubectl create secret tls radar-hub-web-tls-own -n "$NS" --cert=tls.crt --key=tls.key \
  --dry-run=client -o yaml | kubectl apply -f -
```

Then set it in your values and sync:

```yaml
web:
  tls:
    existingSecret: radar-hub-web-tls-own
```

Use a name other than `<fullname>-web-tls`, which the chart's own Secret would use. Keep `tls.key` out of Git. The `kubectl create ... | kubectl apply` form is safe to run again. To renew, run the steps again, then restart the web Deployment. With `web.tls.selfSigned=true`, the web pod's certificate serves the hub's public address, so the hub pod also gets its public half (never the key) at `/etc/radar-hub/web-tls/tls.crt` and can hand it to clusters that must trust it. Behind an Ingress, Gateway or load balancer with its own certificate, the hub gets no such file. Other tools that render without cluster access, such as `helm template` piped to `kubectl apply`, have the same limit.

## White-label logo

When the hub's license allows white-label (a license issued with the `whitelabel` feature on an Enterprise or Custom tier), the web app shows the license's organization name and your logo instead of Radar's: on the sign-in page, the loading screens, the sidebar and the browser tab. A small "Powered by Radar" credit stays at the foot of the sidebar. The name comes from the license and can't be changed on the hub; `branding.brandName` is ignored while white-labeled.

The logo is set from values, base64-encoded, and works with no network access:

```sh
helm upgrade --install radar-hub radar/radar-hub --reuse-values \
  --set-file branding.logo=<(base64 < example-corp-logo.svg) \
  --set-file branding.logoDark=<(base64 < example-corp-logo-white.svg)
```

- `branding.logo`: PNG, SVG, JPEG or WebP. Used on light backgrounds, and on dark ones when `logoDark` is unset.
- `branding.logoDark` (optional): a variant for dark backgrounds. The sign-in page and loading screen are always dark; the sidebar follows the theme.

The two images together may be at most 256 KiB. Helm keeps each release, values included, in a Kubernetes Secret capped at 1 MiB, and the logos appear in it twice, so larger images would make `helm install` or `helm upgrade` fail; the chart refuses them with a clear message instead. An SVG or a compressed PNG is usually a few KiB.

The chart stores them in a ConfigMap mounted into the hub and restarts the hub when they change. Without a white-label license the logo isn't shown and the hub logs a warning. Without a logo, a white-labeled hub shows Radar's mark next to the organization's name.

Requires a Hub release that reads `RADAR_HUB_BRAND_LOGO_FILE`; an older hub ignores these values.

## Limiting who can connect

`networkPolicy.enabled=true` creates NetworkPolicies that limit who can connect
to the web pods, the hub pods and the database, if the chart created it:

| Pods | Who can connect |
|---|---|
| web | the entries in `networkPolicy.web.from` |
| hub | the web pods, the AI agent's Jobs (with `hub.agent.enabled`), and the entries in `networkPolicy.hub.from` |
| bundled Postgres | the hub pods (including the migrations), the AI agent's Jobs, and the entries in `networkPolicy.postgres.from` |
| CloudNativePG instances | the same as the bundled Postgres, plus each other and the CloudNativePG operator's pods (`app.kubernetes.io/name: cloudnative-pg`, its default label) |

Everyone reaches the hub through the web pods: browsers, Radar agents in other
clusters, and MCP clients. List what sits in front of the web Service, for
example an ingress controller, and any Radar in this cluster that connects at
the in-cluster address (`localCluster`, `web.tls.inCluster`, or a localhost
`hub.publicURL`):

```yaml
networkPolicy:
  enabled: true
  web:
    from:
      # The ingress controller's pods.
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: ingress-nginx
        podSelector:
          matchLabels:
            app.kubernetes.io/name: ingress-nginx
      # Radar in this cluster, connecting at the in-cluster address.
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: radar
        podSelector:
          matchLabels:
            app.kubernetes.io/name: radar
```

Entries are standard NetworkPolicy `from` entries (`podSelector`,
`namespaceSelector`, `ipBlock`). The chart refuses misspelled or unknown
fields, because Kubernetes would drop them and leave a selector that matches
everything. An empty `web.from` lets nothing connect to the web pods, which
suits only a hub opened with `kubectl port-forward`. The chart refuses an empty
`web.from` together with `ingress.enabled`, `httpRoute.enabled`, a
`LoadBalancer` or `NodePort` web Service, or `localCluster`, because the hub
would be unreachable.

Also check:

- **Gateway API.** List the Gateway's proxy pods in `web.from`.
- **A load balancer that sends traffic straight to the pods**, with no proxy
  pods in the cluster: for example GKE Ingress or Gateway with container-native
  load balancing, or an AWS Application Load Balancer in IP target mode. Its
  traffic and health checks come from addresses outside the cluster. List them
  in `web.from` as `ipBlock` entries. On Google Cloud that is `35.191.0.0/16`
  and `130.211.0.0/22` for global external load balancers, and `35.191.0.0/16`
  plus your proxy-only subnet for regional and internal ones. For an AWS ALB,
  list the subnets the ALB runs in. Check your provider's docs for the current
  ranges.
- **A LoadBalancer or NodePort web Service** (`service.web.type`). List the
  addresses clients connect from as `ipBlock` entries. Depending on your load
  balancer and network plugin, the address the pod sees can be the client's,
  the load balancer's, or a node's.
- **Traffic from a node's address**, such as an ingress controller on the host
  network, or a Service that rewrites the client's address to the node's. A
  `podSelector` doesn't match it. Whether an `ipBlock` with the nodes'
  addresses does depends on your network plugin: Cilium matches node addresses
  only with `policy-cidr-match-mode: nodes` (off by default), GKE Dataplane V2
  never does, and overlay networks can show a tunnel address instead of the
  node's. If yours can't match it, run the ingress controller in ordinary pods
  and select them with `podSelector`.
- **Prometheus scraping the hub's `/metrics`.** List it in `hub.from`. The web
  pods don't forward `/metrics`.
- **Anything that connects to the hub Service directly**, not through the web
  pods: an Ingress or route you point at the hub Service, or a hub Service you
  expose yourself (`service.hub.type` other than `ClusterIP`). List its source
  in `hub.from`: the ingress controller or Gateway pods, or the clients'
  addresses.
- **Something else that needs the database**, such as a backup job.
  List it in `postgres.from`.
- **Istio ambient mode.** If the hub's namespace is in the ambient mesh, set
  `networkPolicy.istioAmbient=true`. Without it, health checks fail and the web
  pods can't reach the hub. It opens the mesh's tunnel port (15008) and its
  health-check address. Set it also when only the AI agent's sandbox namespace
  is in the mesh, even with `networkPolicy.enabled=false`.

What the policies don't cover:

- They need a network plugin that enforces NetworkPolicy, such as Calico or
  Cilium. Without one, Kubernetes accepts them and nothing is blocked.
- They limit incoming connections only. The hub's own calls out (your identity
  provider, the license server, an external Postgres) are not limited.
- An external Postgres isn't covered. Limit it where it runs.
- `kubectl port-forward` isn't limited.
- Pods are matched by label. Anyone who can create pods in the hub's namespace
  or the sandbox namespace can give a pod the same access as the chart's own.
- Policies add up. Another policy that selects these pods can let more
  clients in.

A pod's own node can always connect to it, so health checks keep working,
except under Istio ambient as above.

## Timeline history

By default the hub's timeline shows what each cluster's Radar still has: its
last 10,000 events, until that Radar restarts. Set the number of days to keep
them in the hub's database instead:

```yaml
hub:
  timelineRetentionDays: 7
postgres:
  bundled:
    persistence:
      size: 50Gi
```

Plan about 1.5 GB for every million events. A cluster often has tens of
thousands of events a day, and a busy one can have over a million.

With the bundled database, the timeline uses up to 70% of the disk. If it gets
there before the days are up, the oldest events are deleted first. The same goes
for `postgres.cnpg`, with the disk of one instance. With your own database, only the number of days limits it, so watch its free space.

## Grow the bundled database disk

Raise `postgres.bundled.persistence.size` and run `helm upgrade`. The database
keeps running, and the new size can take a few minutes to show. You need a
storage class with `allowVolumeExpansion: true`. A disk can't shrink.

If the upgrade fails because the storage can't be resized, set the size back to
what it was and upgrade again. The hub uses this value to know how much history
fits.

After the disk has grown, `helm rollback` to a revision with a smaller size
fails. Run `helm upgrade` with the earlier values instead, but keep the current
disk size. Reinstalling on a kept disk also needs at least its current size.

If the disk was created by chart 1.19.0 or older, grow it with kubectl, then run
`helm upgrade` with the same size:

```sh
kubectl -n <namespace> get pvc    # the one that starts with data- and ends with -postgres-0
kubectl -n <namespace> patch pvc <name> \
  -p '{"spec":{"resources":{"requests":{"storage":"50Gi"}}}}'
```

Uninstalling the chart keeps the disk and its data. So does setting
`postgres.bundled.enabled=false`.

## Values

See [`values.yaml`](values.yaml) for the full set, and
[`values.schema.json`](values.schema.json) for the enforced schema. Invalid
values are rejected at install time rather than surfacing as a broken pod.

## AI agent

Release prerequisite: this feature requires a Hub release with Anthropic provider
support (for `provider: vertex`, Vertex provider support; for
`provider: openai-compatible` and `anthropic.baseUrl`, Hub 1.15.0) and a public `radar-hub-ai-agent-sandbox` image at the same version as
Hub. Chart maintainers must select that verified version in `appVersion` before
publishing this chart; merging chart changes publishes immediately, independently
of the Hub image pipeline. Hub `1.5.0` does not support this configuration.

Off by default. When enabled, each investigation turn runs as a short-lived
Kubernetes Job in its own namespace: the pod has no mounted ServiceAccount
token, reads the cluster only through the Hub's MCP tunnel, and reaches the
model through a sidecar broker that attaches the API key. The key is injected
only into the sidecar container, not the agent container in the same pod.

Pick a provider. `anthropic` talks to `api.anthropic.com` with an Anthropic API
key and works from any cloud; `bedrock` talks to `bedrock-runtime.<region>.amazonaws.com`
with an IAM service-specific credential for `bedrock.amazonaws.com`; `vertex`
talks to Claude on Google Cloud Vertex AI with a service-account key;
`openai-compatible` talks to any model behind an OpenAI-compatible API (see
[Any model](#any-model-openai-compatible) below). Only the selected provider's
broker is mounted and only its credential is written, so the other egress path
does not exist in the pod.

With the bundled evaluation Postgres, set its password explicitly and the
chart derives the DSN the sandbox pod uses:

```bash
helm upgrade --install radar-hub skyhook/radar-hub \
  --set hub.agent.enabled=true \
  --set hub.agent.provider=anthropic \
  --set hub.agent.credentials.apiKey=sk-ant-… \
  --set postgres.bundled.auth.password='<password>'
```

The explicit password is required because a generated one cannot be read back
at render time, so the chart refuses to derive a DSN that would not match the
database. On an existing install that already generated a password, pass that
same value back in from the `<fullname>-postgres` Secret (key `password`);
changing it does not rotate the password inside the database.

With `postgres.cnpg`, install with the agent off first. CloudNativePG then
creates the connection the agent needs, and you pass it on:

```bash
helm upgrade radar-hub skyhook/radar-hub --reuse-values \
  --set hub.agent.enabled=true \
  --set hub.agent.provider=anthropic \
  --set hub.agent.credentials.apiKey=sk-ant-… \
  --set hub.agent.credentials.podDSN="$(kubectl -n <namespace> get secret \
    <fullname>-db-app -o jsonpath='{.data.fqdn-uri}' | base64 -d)"
```

With an external database, set `credentials.podDSN` instead
(`--set hub.agent.credentials.podDSN='postgres://…'`). It is the DSN the
**sandbox pod** resolves, which is not the one the Hub uses — the pod runs in
another namespace, so a bare Service name will not resolve, and the chart
cannot read your Postgres Secret to rewrite the host.

For Vertex, the credential is a GCP service-account key in JSON rather than an
API key, so it goes in `credentials.serviceAccountJSON` (`apiKey` is refused
under this provider). `vertex.project` is required and has no default; the
account needs `roles/aiplatform.user` (or equivalent) on that project.

```bash
helm upgrade --install radar-hub skyhook/radar-hub \
  --set hub.agent.enabled=true \
  --set hub.agent.provider=vertex \
  --set hub.agent.vertex.project=my-gcp-project \
  --set hub.agent.vertex.location=global \
  --set-file hub.agent.credentials.serviceAccountJSON=./sa-key.json \
  --set postgres.bundled.auth.password='<password>'
```

For a sealed-secrets or external-secrets workflow, skip the inline values and
set `hub.agent.credentials.existingSecret` to an object you manage. It must
live in the sandbox namespace and carry `HUB_AGENT_DB_DSN` plus
`HUB_AGENT_ANTHROPIC_API_KEY`, `HUB_AGENT_BEDROCK_API_KEY`,
`HUB_AGENT_VERTEX_CREDENTIALS` (the service-account key JSON) or
`HUB_AGENT_OPENAI_COMPAT_API_KEY` (empty for a keyless model server), matching
the provider.

To reach Claude through a company gateway (LiteLLM, a proxy) instead of
`api.anthropic.com`, keep `provider: anthropic` and set
`hub.agent.anthropic.baseUrl` (needs Hub 1.15.0). The key is sent as both
`x-api-key` and a bearer token.

### Any model (openai-compatible)

`provider: openai-compatible` runs investigations on any model behind an
OpenAI-compatible API: GPT on OpenAI or Azure, Kimi, DeepSeek or gpt-oss on
Amazon Bedrock, Gemini, a company AI gateway, or vLLM and Ollama in your
cluster. It needs Hub 1.15.0. Claude stays the recommended choice; these models
run on a different agent loop, and the Hub's `docs/self-hosted-models.md` lists
which were tested and how they scored.

```bash
helm upgrade --install radar-hub skyhook/radar-hub \
  --set hub.agent.enabled=true \
  --set hub.agent.provider=openai-compatible \
  --set hub.agent.openaiCompatible.baseUrl=https://bedrock-mantle.us-east-1.api.aws/v1 \
  --set hub.agent.openaiCompatible.model=moonshotai.kimi-k2.5 \
  --set hub.agent.credentials.apiKey=<key> \
  --set postgres.bundled.auth.password='<password>'
```

- `openaiCompatible.baseUrl` is the API root **including its version path**
  (`https://api.openai.com/v1`, `https://<resource>.openai.azure.com/openai/v1`,
  `http://vllm.models.svc:8000/v1`). Required, with `openaiCompatible.model`.
- `openaiCompatible.api` is `chat` (default, every compatible server) or
  `responses` (OpenAI's Responses API, for OpenAI reasoning models).
- `openaiCompatible.authHeader` is `bearer` (default) or `api-key` (Azure).
- `openaiCompatible.reasoningEffort` is `low`, `medium` or `high`, for models
  that reason; empty leaves the provider's default.
- `openaiCompatible.maxOutputTokens` caps each model reply; empty is 32000.
  Lower it for a model with a smaller output limit (GPT-4o: 16384), which
  otherwise refuses every request.
- `credentials.apiKey` may be empty for a model server that takes no key.

A model endpoint off port 443 (vLLM, Ollama, a gateway on its own port) needs a
sandbox egress rule:

```yaml
hub:
  agent:
    sandbox:
      networkPolicy:
        extraEgress:
          - to:
              - namespaceSelector:
                  matchLabels:
                    kubernetes.io/metadata.name: models
            ports:
              - { protocol: TCP, port: 11434 }
```

### AI analysis in alerts

`hub.agent.alertAnalysis=true` lets alert rules attach an AI analysis to the
issues they match. It is the fleet-wide kill switch only, and it needs the
engine above: setting it with `hub.agent.enabled=false` is refused at render
time rather than ignored. Three further gates live outside the chart — the
organization's owner must consent, an alert rule must opt in, and the process
must be running the alerts worker (on by default; a web-only replica running
with it disabled does no analysis).

```bash
helm upgrade --install radar-hub skyhook/radar-hub \
  --set hub.agent.enabled=true \
  --set hub.agent.alertAnalysis=true \
  --set hub.agent.provider=anthropic \
  --set hub.agent.credentials.apiKey=sk-ant-… \
  --set postgres.bundled.auth.password='<password>'
```

Analyses draw on the same model account as the investigations you start by
hand, so turning it on adds provider spend that follows how often your rules
fire.

### The sandbox namespace

Jobs land in `<fullname>-sandbox` unless `hub.agent.sandbox.namespace` says
otherwise. `<fullname>` is the release name when it already contains
`radar-hub`, otherwise `<release>-radar-hub`: a release named `radar-hub` uses
`radar-hub-sandbox`, and a release named `rh` uses `rh-radar-hub-sandbox`.
`fullnameOverride` replaces `<fullname>` outright, and `nameOverride` replaces
`radar-hub` in that rule; this also applies to the `<fullname>-postgres`
Secret above. The default is release-scoped so two installs in one cluster get
separate sandboxes, and so a bare install cannot adopt an unrelated namespace
that already happens to exist. Helm will not install over a namespace it does
not own, so a name collision fails the install rather than quietly taking it
over — set `hub.agent.sandbox.create=false` to run in a namespace you
already manage, and the Role, RoleBinding, Secret and NetworkPolicy are still
rendered into it.

The NetworkPolicy allows DNS, outbound HTTPS on port 443, the Hub, and Postgres.
The HTTPS rule is not restricted to model-provider destinations; tighter
destination control requires an egress proxy or CNI-specific policy.
**Enforcement is CNI-dependent** — kindnet ignores
NetworkPolicy entirely, so on such a cluster this is documentation rather than a
control. Use `hub.agent.sandbox.networkPolicy.extraEgress` for a database on
a non-standard port, an egress proxy, or a private model endpoint.

### Private image mirrors

`image.agentSandbox.repository` can select a mirror, but the chart's top-level
`imagePullSecrets` applies only to its static workloads, **not** the sandbox Jobs.
Those Jobs use the `default` ServiceAccount in the sandbox namespace. For a
private mirror, pre-provision that namespace and its registry pull Secret, attach
the pull Secret to its `default` ServiceAccount, and set
`hub.agent.sandbox.create=false`. The pull Secret must exist in the sandbox
namespace; a Secret in the Hub namespace cannot be referenced across namespaces.
Node-level registry authentication is another option. No Kubernetes API token is
mounted in the sandbox pods.
