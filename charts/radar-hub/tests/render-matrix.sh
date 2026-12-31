#!/usr/bin/env bash
# What the chart accepts and refuses, as an executable check.
#
# Two guards live here and neither is visible from reading a values file:
#   - air-gapped requires a hub image this chart can PROVE is >= 1.7.0
#   - unknown keys are rejected rather than ignored
#
# Both were shipped broken. The air-gapped guard was a denylist that waved
# through "v1.4.2" and "latest"; the schema accepted "hub.airgapped" with a
# lowercase g and rendered a deployment that called home while the values file
# said it was sealed. Ad-hoc shell in a terminal found both and then vanished
# with the scrollback, so it lives here now.
#
# Usage: charts/radar-hub/tests/render-matrix.sh
set -uo pipefail
cd "$(dirname "$0")/.."

BASE=(--set hub.publicURL=https://x.example
      --set hub.cookiePassword=0123456789012345678901234567890123
      --set auth.breakGlass.email=a@b.c
      --set auth.breakGlass.password=xxxxxxxxxxxx)

fails=0
check() { # check <description> <expect: render|refuse> <extra args...>
  local desc="$1" expect="$2"; shift 2
  local out rc
  out=$(helm template t . "${BASE[@]}" "$@" 2>&1); rc=$?
  local got; [ $rc -eq 0 ] && got=render || got=refuse
  if [ "$got" = "$expect" ]; then
    printf '  ok    %-46s %s\n' "$desc" "$got"
  else
    printf '  FAIL  %-46s got %s, want %s\n' "$desc" "$got" "$expect"
    [ "$got" = refuse ] && printf '        %s\n' "$(echo "$out" | head -1)"
    fails=$((fails+1))
  fi
}

echo "CloudNativePG database"
CNPG=(--set postgres.bundled.enabled=false --set postgres.cnpg.enabled=true)
check "operator installed"                      render "${CNPG[@]}" --api-versions postgresql.cnpg.io/v1/Cluster
check "rendered without a cluster"              render "${CNPG[@]}"
check "both databases"                          refuse --set postgres.cnpg.enabled=true
check "no values block (--reuse-values)"        render --set postgres.cnpg=null

echo "values files have no duplicate keys"
for f in values.yaml tests/values/*.yaml ci/*.yaml; do
  if out=$(python3 tests/check-duplicate-keys.py "$f" 2>&1); then printf '  ok    %-46s %s\n' "$f" "no duplicates"
  else printf '  FAIL  %-46s %s\n' "$f" "$out"; fails=$((fails+1)); fi
done

echo "air-gapped requires a provable >= 1.7.0 tag"
for tag in 1.7.0 1.7.3 2.0.0; do
  check "airGapped + $tag" render --set hub.airGapped=true --set image.hub.tag="$tag"
done
# Refused because they cannot be CHECKED, not because they are necessarily old.
for tag in 1.4.2 v1.4.2 1.4 0.9.0 latest sha-abc123 1.5.0 1.6.0 1.7.0-rc1; do
  check "airGapped + $tag" refuse --set hub.airGapped=true --set image.hub.tag="$tag"
done
check "old tag with airGapped off" render --set hub.airGapped=false --set image.hub.tag=1.4.2
# The chart's own appVersion is trusted even as a pre-release (an rc chart on
# an rc Hub). The same pre-release set by hand is not.
APP=$(awk -F'"' '/^appVersion:/{print $2}' Chart.yaml)
case "$APP" in
  *-*) check "airGapped + default tag ($APP)" render --set hub.airGapped=true
       check "airGapped + ${APP%%-*}-rc.999 by hand" refuse --set hub.airGapped=true --set image.hub.tag="${APP%%-*}-rc.999" ;;
esac

echo "unknown keys are refused, not ignored"
check "hub.airgapped (lowercase g)"  refuse --set hub.airgapped=true
check "hubb.publicURL (top-level)"   refuse --set hubb.publicURL=x
check "image.hub.tagg"               refuse --set image.hub.tagg=1.5.0
check "auth.breakGlass.emial"        refuse --set auth.breakGlass.emial=a@b.c
# The two blocks that stayed open after the first pass. Both sit deep enough
# that closing a parent does nothing for them, and a typo in either renders a
# working-looking release with the setting silently dropped — a misspelled OIDC
# issuer signs nobody in, a misspelled Vertex project sends the agent nowhere.
check "auth.oidc.issuerr"           refuse --set auth.oidc.issuerr=https://idp.example
check "hub.agent.vertex.projct"     refuse --set hub.agent.vertex.projct=p
check "hub.agent.openaiCompatible.modle" refuse --set hub.agent.openaiCompatible.modle=m
check "hub.agent.prices (removed)"     refuse --set-string hub.agent.prices.inputPerMTok=1

echo "hub.cloudAppURL must be a bare http(s) origin"
check "cloudAppURL https origin"         render --set hub.cloudAppURL=https://app.example
check "cloudAppURL with port"            render --set hub.cloudAppURL=http://localhost:3000
check "cloudAppURL without scheme"       refuse --set hub.cloudAppURL=app.radarhq.io
check "cloudAppURL with trailing slash"   render --set hub.cloudAppURL=https://app.radarhq.io/
check "cloudAppURL max port"             render --set hub.cloudAppURL=https://app.example:65535
check "cloudAppURL IPv6 literal"         render --set 'hub.cloudAppURL=http://[::1]:8080'
check "cloudAppURL with a path"          refuse --set hub.cloudAppURL=https://app.example/org
check "cloudAppURL empty host and port"  refuse --set hub.cloudAppURL=https://:
check "cloudAppURL non-numeric port"     refuse --set hub.cloudAppURL=https://app.example:abc
check "cloudAppURL port out of range"    refuse --set hub.cloudAppURL=https://app.example:99999
check "cloudAppURL port zero"            refuse --set hub.cloudAppURL=https://app.example:0
check "cloudAppURL with userinfo"        refuse --set hub.cloudAppURL=https://u@app.example
check "cloudAppURL with a query"         refuse --set 'hub.cloudAppURL=https://app.example?x'
check "cloudAppURL with a fragment"      refuse --set 'hub.cloudAppURL=https://app.example#x'
check "cloudAppURL with a backslash"     refuse --set 'hub.cloudAppURL=https://app.example\\evil'   # --set unescapes \\ to one backslash

echo "legitimate values still render"
check "image.hub.tag"                render --set image.hub.tag=1.5.0
# Helm reserves `global` for umbrella charts and the parent owns its shape,
# so closing the root schema must not close this.
check "global.imageRegistry"         render --set global.imageRegistry=my.registry.io
check "global.deeply.nested"         render --set global.deeply.nested=1
# A free-form map the operator fills (IRSA and friends).
check "serviceAccount annotation"    render --set 'serviceAccount.annotations.eks\.amazonaws\.com/role-arn=arn:x'

# What the render CONTAINS. Exit status proves the chart accepted the values;
# it does not prove the Deployment got the setting. Every wiring line a values
# key is supposed to produce is asserted here, so deleting the line from the
# template fails this script rather than shipping a chart that renders cleanly
# and does nothing.
render() { helm template t . "${BASE[@]}" "$@" 2>/dev/null; }
envis() { # envis <description> <ENV_NAME> <value> <extra args...>
  local desc="$1" name="$2" val="$3"; shift 3
  if render "$@" | grep -A1 -E "^\s+- name: $name\$" | grep -qE "^\s+value: \"?$val\"?\$"; then
    printf '  ok    %-46s %s=%s\n' "$desc" "$name" "$val"
  else
    printf '  FAIL  %-46s %s is not %s in the render\n' "$desc" "$name" "$val"; fails=$((fails+1))
  fi
}
has() { # has <description> <regex> <extra args...>
  local desc="$1" pat="$2"; shift 2
  if render "$@" | grep -qE -- "$pat"; then printf '  ok    %-46s present\n' "$desc"
  else printf '  FAIL  %-46s missing: %s\n' "$desc" "$pat"; fails=$((fails+1)); fi
}
lacks() { # lacks <description> <regex> <extra args...>
  local desc="$1" pat="$2" out; shift 2
  if ! out=$(render "$@"); then printf '  FAIL  %-46s the chart refused to render\n' "$desc"; fails=$((fails+1))
  elif echo "$out" | grep -qE -- "$pat"; then printf '  FAIL  %-46s present but must not be: %s\n' "$desc" "$pat"; fails=$((fails+1))
  else printf '  ok    %-46s absent\n' "$desc"; fi
}

echo "the values reach the hub Deployment"
AG=(--set hub.airGapped=true --set image.hub.tag=1.7.0)
envis "airGapped sets the variable"        RADAR_HUB_AIR_GAPPED true "${AG[@]}"
lacks "airGapped suppresses licenseServer" 'name: RADAR_HUB_LICENSE_SERVER' "${AG[@]}" --set hub.licenseServer=https://l.example
lacks "default install is not air-gapped" 'name: RADAR_HUB_AIR_GAPPED'
envis "licenseServer is wired when set"    RADAR_HUB_LICENSE_SERVER https://l.example --set hub.licenseServer=https://l.example
lacks "licenseServer absent when empty"    'name: RADAR_HUB_LICENSE_SERVER'
envis "latestRadarVersion is wired"        HUB_LATEST_RADAR_VERSION 1.10.0 --set hub.latestRadarVersion=1.10.0
lacks "latestRadarVersion absent by default" 'name: HUB_LATEST_RADAR_VERSION'
envis "cloudAppURL is wired when set"      RADAR_HUB_CLOUD_APP_URL https://app.example --set hub.cloudAppURL=https://app.example
lacks "cloudAppURL absent when empty"      'name: RADAR_HUB_CLOUD_APP_URL'
envis "airGapped keeps cloudAppURL"        RADAR_HUB_CLOUD_APP_URL https://app.example "${AG[@]}" --set hub.cloudAppURL=https://app.example

echo "the self-signed certificate is told the public host"
envis "selfSigned passes the host, without the port" WEB_TLS_SELF_SIGNED_HOST radar.acme.example --set web.tls.selfSigned=true --set hub.publicURL=https://radar.acme.example:8443
envis "selfSigned passes a bare host"               WEB_TLS_SELF_SIGNED_HOST x.example         --set web.tls.selfSigned=true
lacks "no host env without selfSigned"            'name: WEB_TLS_SELF_SIGNED_HOST'

echo "a localhost publicURL means port-forward, no public address"
SS=(--set web.tls.selfSigned=true)
LH=(--set hub.publicURL=https://localhost:8443)
check "oneCluster.enabled is no longer a value"  refuse --set oneCluster.enabled=true "${SS[@]}"
check "empty publicURL is refused"               refuse --set hub.publicURL=
check "empty publicURL + selfSigned is refused"  refuse --set hub.publicURL= "${SS[@]}"
for url in https://localhost:8443 https://LOCALHOST https://radar.localhost:9443 https://127.0.0.1:8443 https://127.1.2.3 'https://[::1]:8443' https://0.0.0.0:8443 'https://[::]:8443'; do
  check "$url + selfSigned"                      render --set "hub.publicURL=$url" "${SS[@]}"
  check "$url without selfSigned"                refuse --set "hub.publicURL=$url"
  envis "$url is browser-only"                   RADAR_HUB_BROWSER_ONLY_URL true --set "hub.publicURL=$url" "${SS[@]}"
done
ING=(--set ingress.enabled=true --set 'ingress.hosts[0].host=x.example'
     --set 'ingress.hosts[0].paths[0].path=/' --set 'ingress.hosts[0].paths[0].pathType=Prefix')
# http forwards to the web Service's http port (radar-e2e installs this way).
check "http localhost + selfSigned"             render --set hub.publicURL=http://localhost:18080 "${SS[@]}"
check "http 127.0.0.1 + selfSigned"             render --set hub.publicURL=http://127.0.0.1:8443 "${SS[@]}"
check "http [::1] + selfSigned"                 render --set 'hub.publicURL=http://[::1]:8080' "${SS[@]}"
check "http localhost without selfSigned"       refuse --set hub.publicURL=http://localhost:18080
# 0.0.0.0 and [::] listen on every interface: sign-in must not be plain http.
check "http 0.0.0.0 is refused"                 refuse --set hub.publicURL=http://0.0.0.0:8080 "${SS[@]}"
check "http [::] is refused"                    refuse --set 'hub.publicURL=http://[::]:8080' "${SS[@]}"
check "ftp localhost is refused"                refuse --set hub.publicURL=ftp://localhost:8080 "${SS[@]}"
check "http localhost + Ingress is allowed"     render --set hub.publicURL=http://localhost "${ING[@]}"
check "localhost + Ingress skips the guard"      render "${LH[@]}" "${ING[@]}"
check "localhost + HTTPRoute skips the guard"    render "${LH[@]}" --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw'
check "localhost + LoadBalancer skips the guard" render "${LH[@]}" --set service.web.type=LoadBalancer
lacks "localhost + Ingress is not browser-only"  'name: RADAR_HUB_BROWSER_ONLY_URL' "${LH[@]}" "${ING[@]}"
lacks "localhost + HTTPRoute is not browser-only" 'name: RADAR_HUB_BROWSER_ONLY_URL' "${LH[@]}" --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw'
lacks "localhost + LoadBalancer is not browser-only" 'name: RADAR_HUB_BROWSER_ONLY_URL' "${LH[@]}" --set service.web.type=LoadBalancer
envis "localhost + LoadBalancer keeps the in-cluster URL" RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent "${LH[@]}" --set service.web.type=LoadBalancer
envis "cert host for [::1] has no brackets"     WEB_TLS_SELF_SIGNED_HOST ::1 --set 'hub.publicURL=https://[::1]:8443' "${SS[@]}"
envis "cert host for [::] has no brackets"      WEB_TLS_SELF_SIGNED_HOST :: --set 'hub.publicURL=https://[::]:8443' "${SS[@]}"
envis "cert host for [::1] with no port"        WEB_TLS_SELF_SIGNED_HOST ::1 --set 'hub.publicURL=https://[::1]' "${SS[@]}"
envis "cert host for a public IPv6"             WEB_TLS_SELF_SIGNED_HOST 2001:db8::5 --set 'hub.publicURL=https://[2001:db8::5]:8443' "${SS[@]}"
envis "cert host for 127.0.0.1"                 WEB_TLS_SELF_SIGNED_HOST 127\.0\.0\.1 --set hub.publicURL=https://127.0.0.1:8443 "${SS[@]}"
has   "localhost + Ingress keeps the https port" 'name: https' "${LH[@]}" "${ING[@]}" --show-only templates/service.yaml
envis "localhost + Ingress has the in-cluster URL" RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent "${LH[@]}" "${ING[@]}"
envis "localhost origins are the URL alone"      HUB_ALLOWED_ORIGINS https://localhost:8443 "${LH[@]}" "${SS[@]}"
envis "localhost is the public URL"              RADAR_HUB_PUBLIC_URL https://localhost:8443 "${LH[@]}" "${SS[@]}"
envis "localhost cert names localhost"           WEB_TLS_SELF_SIGNED_HOST localhost "${LH[@]}" "${SS[@]}"
# Names that only look local. Each must render the way a public address
# always has: no browser-only flag, no https listener, origins = the URL.
for url in https://x.example https://localhost.example.com https://127.0.0.1.nip.io https://mylocalhost 'https://[::2]' https://0.0.0.1 https://10.0.0.0; do
  lacks "$url is not browser-only"               'name: RADAR_HUB_BROWSER_ONLY_URL' --set "hub.publicURL=$url"
  lacks "$url adds no https port"                'name: https' --set "hub.publicURL=$url" --show-only templates/service.yaml
  lacks "$url adds no in-cluster URL"            'name: RADAR_HUB_IN_CLUSTER_AGENT_URL' --set "hub.publicURL=$url"
  envis "$url origins are the URL alone"         HUB_ALLOWED_ORIGINS "$(printf '%s' "$url" | sed 's/[].[]/\\&/g')" --set "hub.publicURL=$url"
done
lacks "no browser-only flag with selfSigned alone" 'name: RADAR_HUB_BROWSER_ONLY_URL' "${SS[@]}"
envis "in-cluster agent URL on 443"             RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent --set web.tls.selfSigned=true
envis "in-cluster agent URL on a custom port"   RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local:9443/agent --set web.tls.selfSigned=true --set service.web.tlsPort=9443
envis "in-cluster agent URL uses clusterDomain" RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.corp.internal/agent --set web.tls.selfSigned=true --set clusterDomain=corp.internal
envis "in-cluster agent URL uses the release name" RADAR_HUB_IN_CLUSTER_AGENT_URL wss://radar-hub-web.default.svc.cluster.local/agent --set web.tls.selfSigned=true --set fullnameOverride=radar-hub
lacks "no in-cluster agent URL without selfSigned" 'name: RADAR_HUB_IN_CLUSTER_AGENT_URL'

echo "the local cluster"
LC_ID=k3Fg-9pA_x1
LC_TOK=rhc_0123456789abcdefghijABCDEFGHIJ-_0123456789a
secretref() { # secretref <description> <ENV_NAME> <secret> <key> <extra args...>
  local desc="$1" name="$2" sec="$3" key="$4"; shift 4
  if render "$@" | grep -A5 -E "^\s+- name: $name\$" | tr -d '\n' | grep -qE "secretKeyRef:\s+name: \"$sec\"\s+key: \"?$key\"?"; then
    printf '  ok    %-46s %s <- %s/%s\n' "$desc" "$name" "$sec" "$key"
  else
    printf '  FAIL  %-46s %s is not read from %s/%s\n' "$desc" "$name" "$sec" "$key"; fails=$((fails+1))
  fi
}
check "id + token"                              render --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK
check "id + existingSecret"                     render --set localCluster.id=$LC_ID --set localCluster.existingSecret=lc
check "token and existingSecret together"       refuse --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK --set localCluster.existingSecret=lc
check "id without a token"                      refuse --set localCluster.id=$LC_ID
check "token without an id"                     refuse --set localCluster.token=$LC_TOK
check "existingSecret without an id"            refuse --set localCluster.existingSecret=lc
check "id of 10 characters"                     refuse --set localCluster.id=k3Fg-9pA_x --set localCluster.token=$LC_TOK
check "id of 12 characters"                     refuse --set localCluster.id=k3Fg-9pA_x12 --set localCluster.token=$LC_TOK
check "id with a dot"                           refuse --set localCluster.id=k3Fg.9pA_x1 --set localCluster.token=$LC_TOK
check "token without the rhc_ prefix"         refuse --set localCluster.id=$LC_ID --set localCluster.token=${LC_TOK#rhc_}xxxx
check "token of 42 characters after rhc_"       refuse --set localCluster.id=$LC_ID --set localCluster.token=${LC_TOK%?}
check "token of 44 characters after rhc_"       refuse --set localCluster.id=$LC_ID --set localCluster.token=${LC_TOK}x
check "token with a dot"                        refuse --set localCluster.id=$LC_ID --set localCluster.token=${LC_TOK%?}.
envis "id is wired"                             HUB_LOCAL_CLUSTER_ID $LC_ID --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK
envis "name is local"                           HUB_LOCAL_CLUSTER_NAME local --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK
has   "token lands in the chart Secret"         "local-cluster-token: \"$LC_TOK\"" --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK
secretref "token is read from the chart Secret" HUB_LOCAL_CLUSTER_TOKEN t-radar-hub-config local-cluster-token --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK
secretref "existingSecret defaults to key token" HUB_LOCAL_CLUSTER_TOKEN lc token --set localCluster.id=$LC_ID --set localCluster.existingSecret=lc
secretref "existingSecretKey is honoured"       HUB_LOCAL_CLUSTER_TOKEN lc agent-token --set localCluster.id=$LC_ID --set localCluster.existingSecret=lc --set localCluster.existingSecretKey=agent-token
lacks "existingSecret writes no token"          'local-cluster-token:' --set localCluster.id=$LC_ID --set localCluster.existingSecret=lc
lacks "no local cluster by default"             'name: HUB_LOCAL_CLUSTER_'
echo "enrollment key"
EK=rhe_0123456789abcdefghijABCDEFGHIJ-_0123456789a
check "inline key"                              render --set enrollment.key=$EK --set image.hub.tag=1.14.0
check "existingSecret"                          render --set enrollment.existingSecret=ek --set image.hub.tag=1.14.0
check "key and existingSecret together"         refuse --set enrollment.key=$EK --set enrollment.existingSecret=ek --set image.hub.tag=1.14.0
check "key without the rhe_ prefix"             refuse --set enrollment.key=${EK#rhe_}xxxx --set image.hub.tag=1.14.0
check "key of 42 characters after rhe_"         refuse --set enrollment.key=${EK%?} --set image.hub.tag=1.14.0
check "key of 44 characters after rhe_"         refuse --set enrollment.key=${EK}x --set image.hub.tag=1.14.0
has   "key lands in the chart Secret"           "enrollment-key: \"$EK\"" --set enrollment.key=$EK --set image.hub.tag=1.14.0
secretref "key is read from the chart Secret"   HUB_ENROLLMENT_KEY t-radar-hub-config enrollment-key --set enrollment.key=$EK --set image.hub.tag=1.14.0
secretref "existingSecret defaults to key key"  HUB_ENROLLMENT_KEY ek key --set enrollment.existingSecret=ek --set image.hub.tag=1.14.0
secretref "existingSecretKey is honoured"       HUB_ENROLLMENT_KEY ek install-key --set enrollment.existingSecret=ek --set enrollment.existingSecretKey=install-key --set image.hub.tag=1.14.0
check "enrollment map absent (--reuse-values)"  render --set enrollment=null
check "old hub tag with a key"                  refuse --set enrollment.key=$EK --set image.hub.tag=1.12.1
check "old hub tag with existingSecret"         refuse --set enrollment.existingSecret=ek --set image.hub.tag=1.12.1
check "hub tag 1.14.0 with a key"               render --set enrollment.key=$EK --set image.hub.tag=1.14.0
check "hub tag 1.14.0-rc.1 with a key"          refuse --set enrollment.key=$EK --set image.hub.tag=1.14.0-rc.1
check "hub tag 1.12.9 with a key"               refuse --set enrollment.key=$EK --set image.hub.tag=1.12.9
check "hub tag 1.13.0 (before enrollment)"     refuse --set enrollment.key=$EK --set image.hub.tag=1.13.0
check "non-semver hub tag with a key"           render --set enrollment.key=$EK --set image.hub.tag=main-abc123
check "old hub tag without enrollment"          render --set image.hub.tag=1.12.1
lacks "existingSecret writes no key"            'enrollment-key:' --set enrollment.existingSecret=ek --set image.hub.tag=1.14.0
lacks "no enrollment by default"                'name: HUB_ENROLLMENT_'

echo "integrations key"
IK=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
IKP=fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210
check "inline key"                              render --set hub.integrations.key=$IK
check "existingSecret"                          render --set hub.integrations.existingSecret=ik
check "key and existingSecret together"         refuse --set hub.integrations.key=$IK --set hub.integrations.existingSecret=ik
check "previousKey"                             render --set hub.integrations.key=$IK --set hub.integrations.previousKey=$IKP
check "previousKeyExistingSecret"               render --set hub.integrations.key=$IK --set hub.integrations.previousKeyExistingSecret=ikp
check "previousKey and its Secret together"     refuse --set hub.integrations.key=$IK --set hub.integrations.previousKey=$IKP --set hub.integrations.previousKeyExistingSecret=ikp
check "hub.integrations.kye (typo)"             refuse --set hub.integrations.kye=$IK
check "integrations map absent (--reuse-values)" render --set hub.integrations=null
has   "key lands in the chart Secret"           "integrations-key: \"$IK\"" --set hub.integrations.key=$IK
has   "previousKey lands in the chart Secret"   "integrations-key-previous: \"$IKP\"" --set hub.integrations.key=$IK --set hub.integrations.previousKey=$IKP
secretref "key is read from the chart Secret"   HUB_INTEGRATIONS_KEY t-radar-hub-config integrations-key --set hub.integrations.key=$IK
secretref "existingSecret defaults to key key"  HUB_INTEGRATIONS_KEY ik key --set hub.integrations.existingSecret=ik
secretref "existingSecretKey is honoured"       HUB_INTEGRATIONS_KEY ik integrations --set hub.integrations.existingSecret=ik --set hub.integrations.existingSecretKey=integrations
secretref "previousKey from the chart Secret"   HUB_INTEGRATIONS_KEY_PREVIOUS t-radar-hub-config integrations-key-previous --set hub.integrations.key=$IK --set hub.integrations.previousKey=$IKP
secretref "previous Secret defaults to previous-key" HUB_INTEGRATIONS_KEY_PREVIOUS ikp previous-key --set hub.integrations.existingSecret=ik --set hub.integrations.previousKeyExistingSecret=ikp
secretref "previousKeyExistingSecretKey is honoured" HUB_INTEGRATIONS_KEY_PREVIOUS ikp old --set hub.integrations.existingSecret=ik --set hub.integrations.previousKeyExistingSecret=ikp --set hub.integrations.previousKeyExistingSecretKey=old
lacks "existingSecret writes no key"            'integrations-key' --set hub.integrations.existingSecret=ik --set hub.integrations.previousKeyExistingSecret=ikp
lacks "no integrations key by default"          'name: HUB_INTEGRATIONS_KEY'

echo "OpenObserve settings"
envis "allowPrivate is wired"                   HUB_OPENOBSERVE_ALLOW_PRIVATE true --set hub.openobserve.allowPrivate=true
envis "clusterQPS is wired"                     HUB_OPENOBSERVE_CLUSTER_QPS 5 --set hub.openobserve.clusterQPS=5
envis "orgQPS is wired"                         HUB_OPENOBSERVE_ORG_QPS 120 --set hub.openobserve.orgQPS=120
has   "QPS renders as a quoted string"          'value: "120"' --set hub.openobserve.orgQPS=120
lacks "no OpenObserve env by default"           'name: HUB_OPENOBSERVE_'
check "allowPrivate must be a bool"             refuse --set hub.openobserve.allowPrivate=maybe
check "clusterQPS must be above 0"              refuse --set hub.openobserve.clusterQPS=0
check "orgQPS must be an integer"               refuse --set hub.openobserve.orgQPS=fast

echo "Google Workspace groups need a hub that reads them"
GG=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set auth.oidc.googleGroups=true)
check "googleGroups + hub 1.17.0"               render "${GG[@]}" --set image.hub.tag=1.17.0
check "googleGroups + hub 1.16.1"               refuse "${GG[@]}" --set image.hub.tag=1.16.1
check "googleGroups + hub 1.17.0-rc.1"          refuse "${GG[@]}" --set image.hub.tag=1.17.0-rc.1
check "googleGroups + non-semver hub tag"       render "${GG[@]}" --set image.hub.tag=main-abc123
check "googleGroups + clusterAccess=token"      refuse "${GG[@]}" --set image.hub.tag=1.17.0 --set hub.publicURL=https://x.example --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true
check "googleGroups + clusterAccess=idp"        render "${GG[@]}" --set image.hub.tag=1.17.0 --set auth.oidc.clusterAccess=idp
check "googleGroups + clusterAccess=roles"      render "${GG[@]}" --set image.hub.tag=1.17.0 --set auth.oidc.clusterAccess=roles
check "token mode without googleGroups"         render --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set image.hub.tag=1.17.0 --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true

echo "the OIDC issuer's CA bundle"
CAO=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set image.hub.tag=1.18.1)
CAPEM=$'-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----'
envis "inline bundle sets the variable"         RADAR_HUB_OIDC_CA_FILE /etc/radar-hub/oidc-ca/ca.crt "${CAO[@]}" --set-string "auth.oidc.caBundle=$CAPEM"
has   "inline bundle renders its ConfigMap"     'name: t-radar-hub-oidc-ca$' "${CAO[@]}" --set-string "auth.oidc.caBundle=$CAPEM"
envis "existing ConfigMap sets the variable"    RADAR_HUB_OIDC_CA_FILE /etc/radar-hub/oidc-ca/ca.crt "${CAO[@]}" --set auth.oidc.caBundleExistingConfigMap=ca
envis "existing Secret sets the variable"       RADAR_HUB_OIDC_CA_FILE /etc/radar-hub/oidc-ca/ca.crt "${CAO[@]}" --set auth.oidc.caBundleExistingSecret=ca
has   "existing Secret is mounted"              'secretName: "ca"' "${CAO[@]}" --set auth.oidc.caBundleExistingSecret=ca
lacks "no bundle, no variable"                  'name: RADAR_HUB_OIDC_CA_FILE' "${CAO[@]}"
check "two bundle sources"                      refuse "${CAO[@]}" --set auth.oidc.caBundleExistingConfigMap=a --set auth.oidc.caBundleExistingSecret=b
check "bundle without an issuer"                refuse --set auth.oidc.caBundleExistingConfigMap=a
check "inline bundle that is not PEM"           refuse "${CAO[@]}" --set auth.oidc.caBundle=nope
# Same rules as airGapped: an unreadable tag is refused, not waved through.
CAG=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set auth.oidc.caBundleExistingConfigMap=ca)
check "caBundle + default hub image"            render "${CAG[@]}"
for tag in 1.18.1 1.18.3 2.0.0; do
  check "caBundle + $tag"                         render "${CAG[@]}" --set image.hub.tag="$tag"
done
for tag in 1.18.0 1.18.1-rc.1 v1.18.1 1.18 latest sha-abc123; do
  check "caBundle + $tag"                         refuse "${CAG[@]}" --set image.hub.tag="$tag"
done
check "old hub with no caBundle"                render --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set image.hub.tag=1.18.0
# helm upgrade --reuse-values keeps the release's old chart values, which have
# none of the caBundle keys, so they are nil rather than "". Render with the
# last chart released before them as the base and check the Secret's own key
# is mounted.
reuse=$(mktemp -d)
if git show radar-hub-1.18.0:charts/radar-hub/values.yaml > "$reuse/old-values.yaml" 2>/dev/null; then
  cp -R . "$reuse/chart" && cp "$reuse/old-values.yaml" "$reuse/chart/values.yaml"
  if helm template t "$reuse/chart" "${BASE[@]}" "${CAO[@]}" --set auth.oidc.caBundleExistingSecret=ca --set auth.oidc.caBundleExistingKey=tls.crt 2>&1 \
      | grep -A3 'secretName: "ca"' | grep -q 'key: "tls.crt"'; then
    printf '  ok    %-46s %s\n' "reuse-values: existing Secret, custom key" "mounts tls.crt"
  else
    printf '  FAIL  %-46s %s\n' "reuse-values: existing Secret, custom key" "does not mount key tls.crt"; fails=$((fails+1))
  fi
else
  printf '  FAIL  %-46s %s\n' "reuse-values: existing Secret, custom key" "tag radar-hub-1.18.0 not found (fetch tags)"; fails=$((fails+1))
fi
rm -rf "${reuse:?}"

echo "allowed groups need a hub that reads them and groups to read"
AG=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set "auth.oidc.allowedGroups={radar-users}")
check "allowedGroups + hub 1.18.1"              render "${AG[@]}" --set image.hub.tag=1.18.1
check "allowedGroups + hub 1.18.0"              refuse "${AG[@]}" --set image.hub.tag=1.18.0
check "allowedGroups + hub 1.18.1-rc.1"         refuse "${AG[@]}" --set image.hub.tag=1.18.1-rc.1
check "allowedGroups + non-semver hub tag"      refuse "${AG[@]}" --set image.hub.tag=main-abc123
check "allowedGroups + latest"                  refuse "${AG[@]}" --set image.hub.tag=latest
check "allowedGroups + v1.18.1"                 refuse "${AG[@]}" --set image.hub.tag=v1.18.1
check "allowedGroups + hub 1.20.0"              render "${AG[@]}" --set image.hub.tag=1.20.0
check "latest without allowedGroups"            render --set image.hub.tag=latest
check "allowedGroups + empty groupsClaim"       refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set auth.oidc.groupsClaim=
check "allowedGroups without OIDC"              refuse --set "auth.oidc.allowedGroups={radar-users}" --set image.hub.tag=1.18.1
check "allowedGroups + Google, no googleGroups" refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set auth.oidc.issuer=https://accounts.google.com
check "allowedGroups + Google + googleGroups"   render "${AG[@]}" --set image.hub.tag=1.18.1 --set auth.oidc.issuer=https://accounts.google.com --set auth.oidc.googleGroups=true
check "allowedGroups with a comma in a name"    refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=CN=a\\,OU=b"
check "allowedGroups with a blank name"         refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=   "
check "allowedGroups valid + blank name"        refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups={radar-users, }"
check "allowedGroups blank, schema skipped"     refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=   " --skip-schema-validation
check "allowedGroups comma, schema skipped"     refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=CN=a\\,OU=b" --skip-schema-validation
check "allowedGroups null entry, schema skipped" refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=null" --skip-schema-validation
check "allowedGroups number, schema skipped"    refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=42" --skip-schema-validation
check "allowedGroups false, schema skipped"     refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set auth.oidc.allowedGroups=false --skip-schema-validation
check "allowedGroups 0, schema skipped"         refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set auth.oidc.allowedGroups=0 --skip-schema-validation
check "allowedGroups \"\", schema skipped"        refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set-string auth.oidc.allowedGroups= --skip-schema-validation
# Not on top of AG: helm merges a map into the list AG already set.
check "allowedGroups {}, schema skipped"        refuse --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set image.hub.tag=1.18.1 --set-json 'auth.oidc.allowedGroups={}' --skip-schema-validation
check "allowedGroups a string, schema skipped"  refuse "${AG[@]}" --set image.hub.tag=1.18.1 --set-string auth.oidc.allowedGroups=radar-users --skip-schema-validation
check "allowedGroups with a space in a name"    render "${AG[@]}" --set image.hub.tag=1.18.1 --set "auth.oidc.allowedGroups[0]=Platform Admins"

echo "Cluster API join"
CAJ=(--set clusterAPIJoin.enabled=true --set image.hub.tag=1.18.1)
CAJNS=("${CAJ[@]}" --set 'clusterAPIJoin.namespaces={capi-a,capi-b}')
CAJALL=("${CAJ[@]}" --set clusterAPIJoin.allNamespaces=true)
kinds() { render "$@" --show-only templates/cluster-api-join.yaml | awk '/^kind:/{print $2}' | sort | uniq -c | awk '{printf "%s%s=%s", (NR>1?" ":""), $2, $1}'; }
kindsare() { # kindsare <description> <expected "Kind=n ..." sorted by kind> <extra args...>
  local desc="$1" want="$2"; shift 2
  local got; got="$(kinds "$@")"
  if [ "$got" = "$want" ]; then printf '  ok    %-46s %s\n' "$desc" "$got"
  else printf '  FAIL  %-46s got %s, want %s\n' "$desc" "${got:-nothing}" "$want"; fails=$((fails+1)); fi
}
check "listed namespaces"                       render "${CAJNS[@]}"
check "every namespace"                         render "${CAJALL[@]}"
check "on with nowhere to watch"                refuse "${CAJ[@]}"
check "namespaces and allNamespaces together"   refuse "${CAJNS[@]}" --set clusterAPIJoin.allNamespaces=true
check "a blank namespace"                       refuse "${CAJ[@]}" --set 'clusterAPIJoin.namespaces={capi-a,}'
check "a duplicate namespace"                   refuse "${CAJ[@]}" --set 'clusterAPIJoin.namespaces={capi-a,capi-a}'
envis "radar/radar when none are listed"        HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS radar/radar "${CAJNS[@]}" --set-json 'clusterAPIJoin.serviceAccounts=[]'
check "ServiceAccount without a namespace"      refuse "${CAJNS[@]}" --set 'clusterAPIJoin.serviceAccounts={radar}'
check "wildcard ServiceAccount"                 refuse "${CAJNS[@]}" --set 'clusterAPIJoin.serviceAccounts={radar/*}'
check "the default ServiceAccount"              refuse "${CAJNS[@]}" --set 'clusterAPIJoin.serviceAccounts={radar/default}'
check "approval=always"                         refuse "${CAJNS[@]}" --set clusterAPIJoin.approval=always
check "enabled as text"                         refuse --set-string clusterAPIJoin.enabled=false
check "allNamespaces as text"                   refuse "${CAJ[@]}" --set-string clusterAPIJoin.allNamespaces=true
check "trustByDefault as text"                  refuse "${CAJNS[@]}" --set-string clusterAPIJoin.trustByDefault=false
check "clusterAPIJoin.namespace (typo)"         refuse "${CAJ[@]}" --set clusterAPIJoin.namespace=capi-a
check "clusterAPIJoin map absent (--reuse-values)" render --set clusterAPIJoin=null
lacks "nothing rendered when off"               'capi-keysync|cluster-api-join|CLUSTER_API_JOIN'
kindsare "objects for two namespaces"           'Deployment=1 NetworkPolicy=1 Role=3 RoleBinding=3 ServiceAccount=1' "${CAJNS[@]}"
kindsare "objects for every namespace"          'ClusterRole=1 ClusterRoleBinding=1 Deployment=1 NetworkPolicy=1 Role=1 RoleBinding=1 ServiceAccount=1' "${CAJALL[@]}"
kindsare "objects without the NetworkPolicy"    'Deployment=1 Role=3 RoleBinding=3 ServiceAccount=1' "${CAJNS[@]}" --set clusterAPIJoin.networkPolicy.enabled=false
envis "the hub is told it is on"                HUB_CLUSTER_API_JOIN_ENABLED true "${CAJNS[@]}"
envis "the hub is told where the file is"       HUB_CLUSTER_API_JOIN_INVENTORY_FILE /etc/radar-hub/cluster-api-join/clusters.json "${CAJNS[@]}"
envis "approval reaches the hub"                HUB_CLUSTER_API_JOIN_APPROVAL manual "${CAJNS[@]}" --set clusterAPIJoin.approval=manual
envis "trustByDefault reaches the hub"          HUB_CLUSTER_API_JOIN_TRUST_BY_DEFAULT true "${CAJNS[@]}" --set clusterAPIJoin.trustByDefault=true
envis "serviceAccounts are comma joined"        HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS radar/radar,obs/agent "${CAJNS[@]}" --set 'clusterAPIJoin.serviceAccounts={radar/radar,obs/agent}'
envis "issuers are comma joined"                HUB_CLUSTER_API_JOIN_ISSUERS https://a.example,https://b.example "${CAJNS[@]}" --set 'clusterAPIJoin.issuers={https://a.example,https://b.example}'
lacks "no issuers variable by default"          'name: HUB_CLUSTER_API_JOIN_ISSUERS' "${CAJNS[@]}"
envis "organization reaches the hub"            HUB_CLUSTER_API_JOIN_ORGANIZATION org_1 "${CAJNS[@]}" --set clusterAPIJoin.organization=org_1
check "a hub older than 1.18.1"                 refuse "${CAJNS[@]}" --set image.hub.tag=1.18.0
check "a hub tag that is not a version"         render "${CAJNS[@]}" --set image.hub.tag=main-abc123
envis "the controller watches the namespaces"   CAPI_KEYSYNC_NAMESPACES capi-a,capi-b "${CAJNS[@]}"
envis "the controller watches every namespace"  CAPI_KEYSYNC_ALL_NAMESPACES true "${CAJALL[@]}"
envis "the controller is told the ConfigMap"    CAPI_KEYSYNC_CONFIGMAP_NAME t-radar-hub-cluster-api-join "${CAJNS[@]}"
envis "the controller is told its Deployment"   CAPI_KEYSYNC_OWNER_DEPLOYMENT t-radar-hub-capi-keysync "${CAJNS[@]}"
lacks "the ConfigMap is never mounted by subPath" 'subPath' "${CAJNS[@]}" --show-only templates/deployment-hub.yaml
has "the hub starts before the ConfigMap exists" '^ +optional: true$' "${CAJNS[@]}" --show-only templates/deployment-hub.yaml
# The controller creates the ConfigMap, and Kubernetes cannot limit create to
# a name. Everything else it may do is limited to names (the unit tests pin
# each rule); nothing is a wildcard.
lacks "no wildcard in the controller's RBAC"    '"\*"' "${CAJALL[@]}" --show-only templates/cluster-api-join.yaml
creates=$(render "${CAJNS[@]}" --show-only templates/cluster-api-join.yaml | grep -c '"create"')
if [ "$creates" = 1 ]; then printf '  ok    %-46s %s\n' "create appears in one rule only" "$creates"
else printf '  FAIL  %-46s %s rules grant create, want 1\n' "create appears in one rule only" "$creates"; fails=$((fails+1)); fi
# The hub re-reads the mounted file, so the feature must add no annotation
# that restarts the hub pod.
hub_annotations() { render "$@" --show-only templates/deployment-hub.yaml | awk '/^      annotations:/{on=1; next} on && /^      [a-z]/{exit} on'; }
if [ -n "$(hub_annotations)" ] && [ "$(hub_annotations)" = "$(hub_annotations "${CAJNS[@]}")" ]; then printf '  ok    %-46s same as off\n' "hub pod annotations with the feature on"
else printf '  FAIL  %-46s differ from off\n' "hub pod annotations with the feature on"; fails=$((fails+1)); fi
# helm upgrade --reuse-values from a release whose values predate the feature
# has only the keys given on the command line. null removes a default here.
REUSE=("${CAJNS[@]}" --set clusterAPIJoin.serviceAccounts=null --set clusterAPIJoin.networkPolicy=null --set clusterAPIJoin.controller=null --set clusterAPIJoin.approval=null --set clusterAPIJoin.trustByDefault=null --set clusterAPIJoin.issuers=null --set clusterAPIJoin.organization=null --set clusterAPIJoin.allNamespaces=null)
check "only enabled and namespaces set"         render "${REUSE[@]}"
envis "radar/radar without the key"             HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS radar/radar "${REUSE[@]}"
envis "approval auto without the key"           HUB_CLUSTER_API_JOIN_APPROVAL auto "${REUSE[@]}"
envis "not trusted without the key"             HUB_CLUSTER_API_JOIN_TRUST_BY_DEFAULT false "${REUSE[@]}"
kindsare "NetworkPolicy on without the key"     'Deployment=1 NetworkPolicy=1 Role=3 RoleBinding=3 ServiceAccount=1' "${REUSE[@]}"
has   "API server ports without the key"        'port: 6443' "${REUSE[@]}" --show-only templates/cluster-api-join.yaml

echo "Cluster API join token audience"
# Per-cluster ID tokens need token mode on a hub that has them.
TOK=("${CAJNS[@]}" --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true --set image.hub.tag=1.18.1)
TA=clusterAPIJoin.tokenAudience
ANN=(--set "$TA.clusterAnnotation=fleet.example.com/oidc-client-id")
OBJ=(--set "$TA.fromObject.group=fleet.example.com" --set "$TA.fromObject.resource=fleetclusters" --set "$TA.fromObject.fieldPath=status.oidcClient.name")
check "an annotation"                           render "${TOK[@]}" "${ANN[@]}"
check "a label"                                 render "${TOK[@]}" --set "$TA.clusterLabel=fleet.example.com/oidc-client"
check "a field of another object"               render "${TOK[@]}" "${OBJ[@]}"
check "every source, prefix, suffix and scopes" render "${TOK[@]}" "${ANN[@]}" "${OBJ[@]}" --set "$TA.clusterLabel=l" --set "$TA.prefix=oidc-client-" --set "$TA.suffix=-kube" --set "$TA.scopes[0]=audience:server:client_id:{audience}"
check "next to auth.oidc.clusterAudiences"      render "${TOK[@]}" "${ANN[@]}" --set auth.oidc.clusterAudiences.c1.audience=kube-a --set 'auth.oidc.clusterAudiences.c1.scopes={audience:server:client_id:kube-a}'
envis "the hub is told to use the audiences"    RADAR_HUB_OIDC_CLUSTER_AUDIENCES_FROM_CLUSTER_API true "${TOK[@]}" "${ANN[@]}"
lacks "the hub is not told without a source"    'CLUSTER_AUDIENCES_FROM_CLUSTER_API|CAPI_KEYSYNC_AUDIENCE' "${TOK[@]}"
envis "the annotation reaches the controller"   CAPI_KEYSYNC_AUDIENCE_CLUSTER_ANNOTATION fleet.example.com/oidc-client-id "${TOK[@]}" "${ANN[@]}"
envis "the label reaches the controller"        CAPI_KEYSYNC_AUDIENCE_CLUSTER_LABEL fleet.example.com/oidc-client "${TOK[@]}" --set "$TA.clusterLabel=fleet.example.com/oidc-client"
envis "the group reaches the controller"        CAPI_KEYSYNC_AUDIENCE_OBJECT_GROUP fleet.example.com "${TOK[@]}" "${OBJ[@]}"
envis "the resource reaches the controller"     CAPI_KEYSYNC_AUDIENCE_OBJECT_RESOURCE fleetclusters "${TOK[@]}" "${OBJ[@]}"
envis "the field path reaches the controller"   CAPI_KEYSYNC_AUDIENCE_OBJECT_FIELD_PATH status.oidcClient.name "${TOK[@]}" "${OBJ[@]}"
envis "the version reaches the controller"      CAPI_KEYSYNC_AUDIENCE_OBJECT_VERSION v1beta1 "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.version=v1beta1"
lacks "no version variable by default"          'name: CAPI_KEYSYNC_AUDIENCE_OBJECT_VERSION' "${TOK[@]}" "${OBJ[@]}"
lacks "no group variable for a core resource"   'name: CAPI_KEYSYNC_AUDIENCE_OBJECT_GROUP' "${TOK[@]}" --set "$TA.fromObject.resource=configmaps" --set "$TA.fromObject.fieldPath=data.audience"
envis "the prefix reaches the controller"       CAPI_KEYSYNC_AUDIENCE_PREFIX oidc-client- "${TOK[@]}" "${ANN[@]}" --set "$TA.prefix=oidc-client-"
envis "the suffix reaches the controller"       CAPI_KEYSYNC_AUDIENCE_SUFFIX -kube "${TOK[@]}" "${ANN[@]}" --set "$TA.suffix=-kube"
envis "scopes are comma joined"                 CAPI_KEYSYNC_AUDIENCE_SCOPES 'audience:server:client_id:\{audience\},peer:\{audience\}' "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=audience:server:client_id:{audience}" --set "$TA.scopes[1]=peer:{audience}"
has   "the named resource is readable"          'resources: \["fleetclusters"\]' "${TOK[@]}" "${OBJ[@]}" --show-only templates/cluster-api-join.yaml
has   "in its own group only"                   'apiGroups: \["fleet.example.com"\]' "${TOK[@]}" "${OBJ[@]}" --show-only templates/cluster-api-join.yaml
has   "the same rule with allNamespaces"        'resources: \["fleetclusters"\]' "${TOK[@]}" "${OBJ[@]}" --set clusterAPIJoin.namespaces=null --set clusterAPIJoin.allNamespaces=true --show-only templates/cluster-api-join.yaml
lacks "no extra rule for an annotation"         'fleetclusters|fleet.example.com"' "${TOK[@]}" "${ANN[@]}" --show-only templates/cluster-api-join.yaml
lacks "still no wildcard"                      '"\*"' "${TOK[@]}" "${OBJ[@]}" --show-only templates/cluster-api-join.yaml
creates=$(render "${TOK[@]}" "${OBJ[@]}" --show-only templates/cluster-api-join.yaml | grep -c '"create"|"delete"' -E)
if [ "$creates" = 2 ]; then printf '  ok    %-46s %s\n' "no create or delete beyond the ConfigMap's" "$creates"
else printf '  FAIL  %-46s %s rules grant create or delete, want 2\n' "no create or delete beyond the ConfigMap's" "$creates"; fails=$((fails+1)); fi
kindsare "no new objects"                       'Deployment=1 NetworkPolicy=1 Role=3 RoleBinding=3 ServiceAccount=1' "${TOK[@]}" "${ANN[@]}" "${OBJ[@]}"
check "group without a resource"                refuse "${TOK[@]}" --set "$TA.fromObject.group=fleet.example.com"
check "version without a resource"              refuse "${TOK[@]}" --set "$TA.fromObject.version=v1"
check "field path without a resource"           refuse "${TOK[@]}" --set "$TA.fromObject.fieldPath=status.name"
check "resource without a field path"           refuse "${TOK[@]}" --set "$TA.fromObject.resource=fleetclusters"
check "a source outside token mode"             refuse "${CAJNS[@]}" "${ANN[@]}"
check "a source with clusterAccess=idp"         refuse "${TOK[@]}" "${ANN[@]}" --set auth.oidc.clusterAccess=idp --set auth.oidc.groupsClaim=groups
check "a source with the access token relayed"  refuse "${TOK[@]}" "${ANN[@]}" --set auth.oidc.clusterToken=access_token --set auth.oidc.clusterTokenAudience=api
check "a source with the MCP token exchange"    refuse "${TOK[@]}" "${ANN[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.tokenExchange.strategy=rfc8693
check "the MCP token exchange without a source" render "${TOK[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.tokenExchange.strategy=rfc8693
check "a source on hub 1.18.0"                  refuse "${TOK[@]}" "${ANN[@]}" --set image.hub.tag=1.18.0
check "a source on hub latest"                  refuse "${TOK[@]}" "${ANN[@]}" --set image.hub.tag=latest
check "prefix with no source"                   refuse "${TOK[@]}" --set "$TA.prefix=oidc-client-"
check "suffix with no source"                   refuse "${TOK[@]}" --set "$TA.suffix=-kube"
check "scopes with no source"                   refuse "${TOK[@]}" --set "$TA.scopes={groups}"
check "a scope with a space"                    refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=openid groups"
check "a scope every cluster would share"       refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=groups"
check "a scope with a comma"                    refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=a\\,b"
check "a wildcard resource"                     refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.resource=*"
check "a wildcard group"                        refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.group=*"
check "a field path with a list index"          refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.fieldPath=status.clients[0].name"
check "tokenAudience.clusterAnotation (typo)"   refuse "${TOK[@]}" --set "$TA.clusterAnotation=x"
# The same refusals from the templates when the schema is skipped.
check "a scope with a space, schema skipped"    refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=openid groups" --skip-schema-validation
check "nine scopes"                             refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes={s0:\{audience\},s1:\{audience\},s2:\{audience\},s3:\{audience\},s4:\{audience\},s5:\{audience\},s6:\{audience\},s7:\{audience\},s8:\{audience\}}"
check "nine scopes, schema skipped"             refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes={s0:\{audience\},s1:\{audience\},s2:\{audience\},s3:\{audience\},s4:\{audience\},s5:\{audience\},s6:\{audience\},s7:\{audience\},s8:\{audience\}}" --skip-schema-validation
check "eight scopes"                            render "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes={s0:\{audience\},s1:\{audience\},s2:\{audience\},s3:\{audience\},s4:\{audience\},s5:\{audience\},s6:\{audience\},s7:\{audience\}}"
check "a scope with a comma, schema skipped"    refuse "${TOK[@]}" "${ANN[@]}" --set "$TA.scopes[0]=a\\,b" --skip-schema-validation
check "an empty scope, schema skipped"          refuse "${TOK[@]}" "${ANN[@]}" --set-string "$TA.scopes[0]=" --skip-schema-validation
check "an annotation with a space, schema skipped" refuse "${TOK[@]}" --set "$TA.clusterAnnotation=a b" --skip-schema-validation
check "a label with a comma, schema skipped"    refuse "${TOK[@]}" --set "$TA.clusterLabel=a\\,b" --skip-schema-validation
check "a wildcard resource, schema skipped"     refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.resource=*" --skip-schema-validation
check "two resources in one, schema skipped"    refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.resource=fleetclusters\\,secrets" --skip-schema-validation
check "a wildcard group, schema skipped"        refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.group=*" --skip-schema-validation
check "a version with a space, schema skipped"  refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.version=v1 v2" --skip-schema-validation
check "a list index, schema skipped"            refuse "${TOK[@]}" "${OBJ[@]}" --set "$TA.fromObject.fieldPath=status.clients[0].name" --skip-schema-validation
# Off: the values are ignored like the rest of clusterAPIJoin.
check "half-set values with the feature off"    render --set "$TA.fromObject.group=fleet.example.com" --set "$TA.prefix=p"
lacks "nothing rendered for them when off"      'CLUSTER_AUDIENCES_FROM_CLUSTER_API|CAPI_KEYSYNC|fleetclusters' "${ANN[@]}" "${OBJ[@]}"
check "tokenAudience map absent (--reuse-values)" render "${CAJNS[@]}" --set "$TA=null"

echo "Cluster API join trusted peer"
TP=(--set "$TA.trustedPeer.group=idp.example.com" --set "$TA.trustedPeer.resource=oidcclients" --set "$TA.trustedPeer.namespace=idp" --set "$TA.trustedPeer.fieldPath=spec.trustedPeers")
check "a trusted peer next to a source"         render "${TOK[@]}" "${OBJ[@]}" "${TP[@]}"
has   "its Role is in the named namespace"      'name: t-radar-hub-capi-keysync-trusted-peer' "${TOK[@]}" "${OBJ[@]}" "${TP[@]}"
envis "the value defaults to the client ID"     CAPI_KEYSYNC_TRUSTED_PEER_VALUE c "${TOK[@]}" "${OBJ[@]}" "${TP[@]}"
lacks "nothing rendered for it when unset"      '"watch", "patch"|trusted-peer|TRUSTED_PEER' "${TOK[@]}" "${OBJ[@]}"
check "no source to name the objects"           refuse "${TOK[@]}" "${TP[@]}"
check "the object named by an annotation"       refuse "${TOK[@]}" "${ANN[@]}" "${TP[@]}"
check "an annotation read ahead of the object"  refuse "${TOK[@]}" "${ANN[@]}" "${OBJ[@]}" "${TP[@]}"
check "a label read ahead of the object"        refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.clusterLabel=fleet.example.com/oidc-client-id"
check "no namespace"                            refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.namespace="
check "a wildcard resource, schema skipped"     refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.resource=*" --skip-schema-validation
check "a wildcard group, schema skipped"        refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.group=*" --skip-schema-validation
check "two namespaces, schema skipped"          refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.namespace=idp\,kube-system" --skip-schema-validation
check "a field under metadata"                  refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.fieldPath=metadata.finalizers"
check "a value with a quote, schema skipped"    refuse "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --set "$TA.trustedPeer.value=a\"b" --skip-schema-validation
check "trusted peer values with the feature off" render "${TP[@]}"

echo "Cluster API join on NKP"
NKP=(--set platform=nkp --set image.hub.tag=1.18.2)
# platform nkp needs every namespace watched: TOK without the namespace list.
TOKALL=("${CAJALL[@]}" --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true)
check "nkp in token mode"                       render "${TOKALL[@]}" "${NKP[@]}"
check "nkp outside token mode"                  render "${CAJALL[@]}" "${NKP[@]}"
envis "the platform reaches the controller"     CAPI_KEYSYNC_PLATFORM nkp "${TOKALL[@]}" "${NKP[@]}"
envis "the hub's client ID reaches it"          CAPI_KEYSYNC_NKP_HUB_CLIENT_ID c "${TOKALL[@]}" "${NKP[@]}"
envis "the hub is told to use the audiences"    RADAR_HUB_OIDC_CLUSTER_AUDIENCES_FROM_CLUSTER_API true "${TOKALL[@]}" "${NKP[@]}"
has   "the Dex clients Role is in kommander"    'name: t-radar-hub-capi-keysync-trusted-peer' "${TOKALL[@]}" "${NKP[@]}"
has   "KommanderClusters are readable"          'resources: \["kommanderclusters"\]' "${TOKALL[@]}" "${NKP[@]}" --show-only templates/cluster-api-join.yaml
kindsare "Dex client Role, KommanderCluster read, policy" 'ClusterRole=1 ClusterRoleBinding=1 Deployment=1 NetworkPolicy=1 Role=2 RoleBinding=2 ServiceAccount=1 ValidatingAdmissionPolicy=1 ValidatingAdmissionPolicyBinding=1' "${TOKALL[@]}" "${NKP[@]}"
check "refused where the admission API is missing" refuse "${TOKALL[@]}" "${NKP[@]}" --api-versions v1/ConfigMap
has   "the admission policy with the API"       'kind: ValidatingAdmissionPolicy$' "${TOKALL[@]}" "${NKP[@]}" --api-versions v1/ConfigMap --api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy
lacks "no admission policy outside token mode"  'kind: ValidatingAdmissionPolicy' "${CAJALL[@]}" "${NKP[@]}"
lacks "no admission policy for a generic peer"  'kind: ValidatingAdmissionPolicy' "${TOK[@]}" "${OBJ[@]}" "${TP[@]}" --api-versions v1/ConfigMap --api-versions admissionregistration.k8s.io/v1/ValidatingAdmissionPolicy
lacks "no Dex access outside token mode"        'trusted-peer|kommanderclusters|NKP_HUB_CLIENT_ID|CLUSTER_AUDIENCES_FROM_CLUSTER_API' "${CAJALL[@]}" "${NKP[@]}"
lacks "nothing NKP without the platform"        'CAPI_KEYSYNC_PLATFORM|trusted-peer|kommander' "${TOK[@]}"
check "an unknown platform"                     refuse "${TOK[@]}" --set platform=rancher
check "an unknown platform, schema skipped"     refuse "${TOK[@]}" --set platform=rancher --skip-schema-validation
check "an unknown platform, join off, schema skipped" refuse --set platform=rancher --skip-schema-validation
check "clusterAPIJoin.platform (moved to the top)" refuse "${TOK[@]}" --set clusterAPIJoin.platform=nkp
check "nkp with a namespace list"               refuse "${TOK[@]}" "${NKP[@]}"
check "nkp with a hand-set annotation"          refuse "${TOKALL[@]}" "${NKP[@]}" "${ANN[@]}"
check "nkp with a hand-set scope"               refuse "${CAJALL[@]}" "${NKP[@]}" --set "$TA.scopes[0]=audience:server:client_id:{audience}"
check "nkp with fromObject"                     refuse "${TOKALL[@]}" "${NKP[@]}" "${OBJ[@]}"
check "nkp with fromObject, schema skipped"     refuse "${TOKALL[@]}" "${NKP[@]}" "${OBJ[@]}" --skip-schema-validation
check "nkp with a trusted peer"                 refuse "${TOKALL[@]}" "${NKP[@]}" --set "$TA.trustedPeer.resource=oidcclients" --set "$TA.trustedPeer.namespace=idp" --set "$TA.trustedPeer.fieldPath=spec.trustedPeers"
check "nkp with the access token relayed"       refuse "${TOKALL[@]}" "${NKP[@]}" --set auth.oidc.clusterToken=access_token --set auth.oidc.clusterTokenAudience=api
check "nkp with the MCP token exchange"         refuse "${TOKALL[@]}" "${NKP[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.tokenExchange.strategy=rfc8693
check "nkp on hub 1.18.2"                       render "${TOKALL[@]}" "${NKP[@]}" --set image.hub.tag=1.18.2
check "nkp on hub 1.18.1"                       refuse "${TOKALL[@]}" "${NKP[@]}" --set image.hub.tag=1.18.1
check "nkp on hub 1.18.2-other.1 by hand"       refuse "${TOKALL[@]}" "${NKP[@]}" --set image.hub.tag=1.18.2-other.1
check "nkp outside token mode on hub 1.18.1"    refuse "${CAJALL[@]}" "${NKP[@]}" --set image.hub.tag=1.18.1
check "nkp outside token mode on hub latest"    refuse "${CAJALL[@]}" "${NKP[@]}" --set image.hub.tag=latest
lacks "one CA source with your own caBundle"    'caBundleExistingSecret' "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set "clusterAPIJoin.radar.values.auth.userTokenServer.caBundle=x" --show-only templates/cluster-api-install-radar.yaml
check "nkp with a fixed Radar namespace"        refuse "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.namespace=tenant-a
check "nkp with namespaceFromCluster"           render "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.namespaceFromCluster=true
check "nkp with a proxy url of your own"        refuse "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.values.auth.userTokenServer.url=https://p.example
check "nkp with an empty proxy url"             render "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set-string clusterAPIJoin.radar.values.auth.userTokenServer.url=
check "nkp with the feature off"                render --set platform=nkp
check "nkp with the feature off, any hub"       render --set platform=nkp --set image.hub.tag=latest
has   "Radar goes to the proxy in token mode"   'kube-oidc-proxy.\{\{ .Cluster.metadata.namespace \}\}.svc:443' "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --show-only templates/cluster-api-install-radar.yaml
has   "and keeps it with an empty url"          'url: https://kube-oidc-proxy' "${TOKALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set-string clusterAPIJoin.radar.values.auth.userTokenServer.url= --show-only templates/cluster-api-install-radar.yaml
lacks "no proxy outside token mode"             'kube-oidc-proxy' "${CAJALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true

echo "Cluster API join installs Radar"
IR=("${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2)
IRV=clusterAPIJoin.radar.values
hcps() { render "$@" --show-only templates/cluster-api-install-radar.yaml | grep -c '^kind: HelmChartProxy$'; }
hcpsare() { # hcpsare <description> <count> <extra args...>
  local desc="$1" want="$2"; shift 2
  local got; got="$(hcps "$@")"
  if [ "$got" = "$want" ]; then printf '  ok    %-46s %s\n' "$desc" "$got"
  else printf '  FAIL  %-46s got %s, want %s\n' "$desc" "$got" "$want"; fails=$((fails+1)); fi
}
lacks "nothing rendered when off"               'HelmChartProxy|install-radar' "${CAJNS[@]}"
hcpsare "one object per watched namespace"      2 "${IR[@]}"
check "a pre-release version"                   render "${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2-rc.1
check "a patch range as the version"            render "${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.x
check "a minor range as the version"            render "${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true --set-string 'clusterAPIJoin.radar.chart.version=^1.24.2'
check "without clusterAPIJoin.enabled"          refuse --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2
check "with allNamespaces"                      render "${CAJALL[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2
check "allNamespaces with a registry Secret"     render "${CAJALL[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2 --set clusterAPIJoin.radar.chart.credentialsSecret=regcred
check "allNamespaces with a registry CA Secret"  render "${CAJALL[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2 --set clusterAPIJoin.radar.chart.caSecret=regca
check "the default chart version"               render "${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true
check "an empty chart version"                  refuse "${CAJNS[@]}" --set clusterAPIJoin.radar.enabled=true --set-string clusterAPIJoin.radar.chart.version=
check "a plain http chart repository"           refuse "${IR[@]}" --set clusterAPIJoin.radar.chart.repoURL=http://charts.internal
check "an http hub address"                     refuse "${IR[@]}" --set hub.publicURL=http://hub.example.com
check "a localhost hub address"                 refuse "${IR[@]}" --set hub.publicURL=https://localhost:8443 --set web.tls.selfSigned=true
check "a namespace with a template in it"       refuse "${IR[@]}" --set 'clusterAPIJoin.radar.namespace=ns-{{ .Cluster.metadata.namespace }}'
check "Radar as the default ServiceAccount"     refuse "${IR[@]}" --set $IRV.serviceAccount.create=false
check "enabled as text"                         refuse "${CAJNS[@]}" --set-string clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2
check "clusterAPIJoin.radar.chart.verson (typo)"        refuse "${IR[@]}" --set clusterAPIJoin.radar.chart.verson=1.24.2
check "clusterAPIJoin.radar.selector (typo)"            refuse "${IR[@]}" --set clusterAPIJoin.radar.selector.matchLabels.a=b
check "a selector with matchLabel (typo)"       refuse "${IR[@]}" --set clusterAPIJoin.radar.clusterSelector.matchLabel.a=b
check "clusterAPIJoin.radar map absent (--reuse-values)" render "${CAJNS[@]}" --set clusterAPIJoin.radar=null
# Helm lists kinds only after asking a cluster. --api-versions stands in for that.
check "a cluster without the add-on provider"   refuse "${IR[@]}" --api-versions v1/ConfigMap
check "a cluster with the add-on provider"      render "${IR[@]}" --api-versions v1/ConfigMap --api-versions addons.cluster.x-k8s.io/v1alpha1/HelmChartProxy
envis "the hub accepts what is installed"       HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS obs/agent-radar "${IR[@]}" --set clusterAPIJoin.radar.namespace=obs --set clusterAPIJoin.radar.releaseName=agent
envis "one account per namespace"               HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS capi-a/radar,capi-b/radar "${IR[@]}" --set clusterAPIJoin.radar.namespaceFromCluster=true --set-json 'clusterAPIJoin.serviceAccounts=[]'
envis "no listed account on nkp"                HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS '' "${CAJALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2 --set-json 'clusterAPIJoin.serviceAccounts=[]'
envis "Radar per cluster namespace on nkp"      HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNT_IN_CLUSTER_NAMESPACE radar "${CAJALL[@]}" "${NKP[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2 --set-json 'clusterAPIJoin.serviceAccounts=[]'
envis "the hub is told the chart installs Radar"  HUB_CLUSTER_API_JOIN_INSTALLS_RADAR true "${IR[@]}"
lacks "the hub is not told so when it is off"     'HUB_CLUSTER_API_JOIN_INSTALLS_RADAR' "${CAJNS[@]}"
has   "Radar's self-upgrade is off"             '^    disableSelfUpgrade: true$' "${IR[@]}"
lacks "no cluster name is passed"               'clusterName' "${IR[@]}" --show-only templates/cluster-api-install-radar.yaml
check "a cluster name in the Radar values"      refuse "${IR[@]}" --set clusterAPIJoin.radar.values.cloud.clusterName=prod-1
has   "the hub address reaches Radar"           '^      hubURL: https://x.example$' "${IR[@]}"
# The ServiceAccount name the hub accepts must be the one the Radar chart
# creates. Render the Radar chart next to this one and compare.
RADAR_CHART="${RADAR_CHART:-../radar}"
sa_agrees() { # sa_agrees <description> <release> <radar chart args...>
  local desc="$1" release="$2"; shift 2
  local hubargs=() arg
  for arg in "$@"; do case "$arg" in --set) hubargs+=(--set) ;; *) hubargs+=("$IRV.$arg") ;; esac; done
  local want got
  want=$(helm template "$release" "$RADAR_CHART" -n radar "$@" --show-only templates/serviceaccount.yaml 2>/dev/null | awk '/^kind: ServiceAccount/{k=1} k && /^  name:/{print $2; exit}')
  got=$(render "${IR[@]}" --set-json 'clusterAPIJoin.serviceAccounts=[]' --set clusterAPIJoin.radar.releaseName="$release" ${hubargs[@]+"${hubargs[@]}"} | grep -A1 -E '^\s+- name: HUB_CLUSTER_API_JOIN_SERVICE_ACCOUNTS$' | awk -F'"' '/value:/{print $2}')
  if [ -n "$want" ] && [ "$got" = "radar/$want" ]; then printf '  ok    %-46s %s\n' "$desc" "$got"
  else printf '  FAIL  %-46s hub accepts %s, the Radar chart creates %s\n' "$desc" "${got:-nothing}" "${want:-nothing}"; fails=$((fails+1)); fi
}
sa_agrees "ServiceAccount: release radar"            radar
sa_agrees "ServiceAccount: release radar-agent"      radar-agent
sa_agrees "ServiceAccount: release agent"            agent
sa_agrees "ServiceAccount: a 53 character release"   a2345678901234567890123456789012345678901234567890123
sa_agrees "ServiceAccount: fullnameOverride"         agent --set fullnameOverride=viewer
sa_agrees "ServiceAccount: nameOverride"             my-view --set nameOverride=view
sa_agrees "ServiceAccount: serviceAccount.name"      agent --set serviceAccount.name=custom
# The values the chart fills in must be values the Radar chart accepts, in
# every cluster access mode, and must give Radar the access the hub expects.
# The Radar chart in this repository is the last published one; until it has
# cloud.enrollment.serviceAccountToken there is nothing to check it against
# here. Point RADAR_CHART at deploy/helm/radar of a Radar checkout that has it.
OIDC=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s)
IDP=("${OIDC[@]}" --set auth.oidc.clusterAccess=idp --set auth.oidc.groupsClaim=groups)
TOKEN=("${OIDC[@]}" --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true)
radar_values="${TMPDIR:-/tmp}/install-radar-values.$$.yaml"
radar_out="${TMPDIR:-/tmp}/install-radar-render.$$.yaml"
# radar_renders <description> <hub args...>: renders the hub chart, takes the
# HelmChartProxy's valuesTemplate (with allNamespaces, the one in the
# installer ConfigMap) and renders the Radar chart with it, into
# $radar_out. Returns 1, and counts a failure, when either render fails.
# The hub chart renders from RADAR_FROM plus the hub args.
RADAR_FROM=("${IR[@]}")
radar_renders() {
  local desc="$1"; shift
  if ! render "${RADAR_FROM[@]}" "$@" --show-only templates/cluster-api-install-radar.yaml | python3 -c '
import json, sys, yaml
doc = next(d for d in yaml.safe_load_all(sys.stdin) if d)
spec = json.loads(doc["data"]["spec.json"]) if doc["kind"] == "ConfigMap" else doc["spec"]
sys.stdout.write(spec["valuesTemplate"].replace("{{ .Cluster.metadata.name }}", "c1").replace("{{ .Cluster.metadata.namespace }}", "capi-a"))' > "$radar_values" 2>/dev/null; then
    printf '  FAIL  %-46s %s\n' "$desc" "the hub chart did not render"; fails=$((fails+1)); return 1
  fi
  local out
  if out=$(helm template radar "$RADAR_CHART" -n radar -f "$radar_values" 2>&1 > "$radar_out"); then return 0; fi
  printf '  FAIL  %-46s %s\n' "$desc" "$(echo "$out" | head -3)"; fails=$((fails+1)); return 1
}
# radar_access <description> <credentials: user-token|impersonate> <hub-role bindings: yes|no> <hub args...>
radar_access() {
  local desc="$1" creds="$2" bindings="$3"; shift 3
  radar_renders "$desc" "$@" || return
  local got_creds=impersonate got_bindings=no
  grep -A1 -E '^\s+- name: RADAR_AUTH_K8S_CREDENTIALS$' "$radar_out" | grep -qE 'value: "?user-token"?$' && got_creds=user-token
  grep -qE '^\s+name: radar:owner$' "$radar_out" && got_bindings=yes
  if [ "$got_creds" = "$creds" ] && [ "$got_bindings" = "$bindings" ]; then
    printf '  ok    %-46s %s, hub-role bindings %s\n' "$desc" "$got_creds" "$got_bindings"
  else
    printf '  FAIL  %-46s got %s, hub-role bindings %s; want %s, %s\n' "$desc" "$got_creds" "$got_bindings" "$creds" "$bindings"; fails=$((fails+1))
  fi
}
if grep -q serviceAccountToken "$RADAR_CHART/values.yaml"; then
  radar_access "Radar chart, roles"                     impersonate yes
  radar_access "Radar chart, idp"                       impersonate no  "${IDP[@]}"
  radar_access "Radar chart, token"                     user-token  no  "${TOKEN[@]}"
  radar_access "Radar chart, idp + defaultRbac.create=true" impersonate yes "${IDP[@]}" --set $IRV.cloud.defaultRbac.create=true
  # A proxy in front of the API server is per site: the operator adds it to
  # clusterAPIJoin.radar.values and it reaches Radar as given.
  if grep -q userTokenServer "$RADAR_CHART/values.yaml"; then
    if radar_renders "Radar chart, token + userTokenServer" "${TOKEN[@]}" --set $IRV.auth.userTokenServer.url=https://oidc-proxy.example; then
      if grep -qF 'https://oidc-proxy.example' "$radar_out"; then
        printf '  ok    %-46s %s\n' "Radar chart, token + userTokenServer" "render, proxy passed"
      else
        printf '  FAIL  %-46s %s\n' "Radar chart, token + userTokenServer" "the proxy address is not in the render"; fails=$((fails+1))
      fi
    fi
  else
    printf '  skip  %-46s %s\n' "Radar chart, token + userTokenServer" "this Radar chart has no auth.userTokenServer"
  fi
  # platform nkp fills in NKP's kube-oidc-proxy; an empty url in
  # clusterAPIJoin.radar.values must not leave Radar a CA without an address.
  if grep -q userTokenServer "$RADAR_CHART/values.yaml"; then
    # platform nkp needs every namespace watched.
    RADAR_FROM=("${CAJALL[@]}" --set clusterAPIJoin.radar.enabled=true --set clusterAPIJoin.radar.chart.version=1.24.2)
    for nkpcase in omitted empty; do
      nkpargs=("${TOKEN[@]}" "${NKP[@]}")
      [ "$nkpcase" = empty ] && nkpargs+=(--set-string $IRV.auth.userTokenServer.url=)
      if radar_renders "Radar chart, nkp, proxy url $nkpcase" "${nkpargs[@]}"; then
        if grep -qF 'https://kube-oidc-proxy.' "$radar_out"; then
          printf '  ok    %-46s %s\n' "Radar chart, nkp, proxy url $nkpcase" "render, proxy passed"
        else
          printf '  FAIL  %-46s %s\n' "Radar chart, nkp, proxy url $nkpcase" "the proxy address is not in the render"; fails=$((fails+1))
        fi
      fi
    done
    RADAR_FROM=("${IR[@]}")
  fi
  rm -f "$radar_values" "$radar_out"
else
  printf '  skip  %-46s %s\n' "the Radar chart accepts the values" "$RADAR_CHART has no cloud.enrollment.serviceAccountToken yet"
fi
check "token + Radar impersonating"             refuse "${IR[@]}" "${TOKEN[@]}" --set $IRV.auth.kubernetesCredentials=impersonate
check "token + hub-role bindings"               refuse "${IR[@]}" "${TOKEN[@]}" --set $IRV.cloud.defaultRbac.create=true
check "token + hub-role bindings as text"       refuse "${IR[@]}" "${TOKEN[@]}" --set-string $IRV.cloud.defaultRbac.create=true
check "token + the values it sets anyway"       render "${IR[@]}" "${TOKEN[@]}" --set $IRV.auth.kubernetesCredentials=user-token --set $IRV.cloud.defaultRbac.create=false
check "roles + Radar on people's tokens"        refuse "${IR[@]}" --set $IRV.auth.kubernetesCredentials=user-token
check "idp + Radar on people's tokens"          refuse "${IR[@]}" "${IDP[@]}" --set $IRV.auth.kubernetesCredentials=user-token
check "roles + no hub-role bindings"            render "${IR[@]}" --set $IRV.cloud.defaultRbac.create=false

echo "web certificate"
has   "selfSigned renders the TLS Secret"       'name: t-radar-hub-web-tls' "${SS[@]}"
has   "the Secret is type kubernetes.io/tls"    'type: kubernetes.io/tls' "${SS[@]}"
has   "the Secret is kept on uninstall"         'helm.sh/resource-policy: keep' "${SS[@]}"
has   "web pod mounts the Secret read-only"     'secretName: "t-radar-hub-web-tls"' "${SS[@]}"
has   "mount path"                              'mountPath: /etc/radar-hub/tls' "${SS[@]}"
envis "web pod gets the cert dir"               WEB_TLS_CERT_DIR /etc/radar-hub/tls "${SS[@]}"
has   "localCluster also gets the Secret"       'name: t-radar-hub-web-tls' --set localCluster.id=k3Fg-9pA_x1 --set localCluster.existingSecret=lc
lacks "existingSecret renders no Secret"        'kind: Secret\n.*web-tls' "${SS[@]}" --set web.tls.existingSecret=mine
lacks "existingSecret renders no generated name" 'name: t-radar-hub-web-tls' "${SS[@]}" --set web.tls.existingSecret=mine
has   "existingSecret is the one mounted"       'secretName: "mine"' "${SS[@]}" --set web.tls.existingSecret=mine
envis "existingSecret still sets the cert dir"  WEB_TLS_CERT_DIR /etc/radar-hub/tls "${SS[@]}" --set web.tls.existingSecret=mine
lacks "no TLS Secret without selfSigned"        'web-tls'
lacks "no cert dir without selfSigned"          'WEB_TLS_CERT_DIR'
lacks "no TLS mount without selfSigned"         'mountPath: /etc/radar-hub/tls'
has   "hub mounts only tls.crt of the cert"     'path: tls.crt' "${SS[@]}"
has   "hub gets the CA file path"               'value: /etc/radar-hub/web-tls/tls.crt' "${SS[@]}"
has   "hub web-tls mount is read-only"          'mountPath: /etc/radar-hub/web-tls' "${SS[@]}"
has   "hub mounts existingSecret's tls.crt"     'secretName: "mine"' "${SS[@]}" --set web.tls.existingSecret=mine
lacks "localCluster alone: no CA file"          'HUB_WEB_TLS_CA_FILE' --set localCluster.id=k3Fg-9pA_x1 --set localCluster.existingSecret=lc
lacks "localCluster alone: no hub mount"        'mountPath: /etc/radar-hub/web-tls' --set localCluster.id=k3Fg-9pA_x1 --set localCluster.existingSecret=lc
lacks "Ingress + inCluster: no CA file"         'HUB_WEB_TLS_CA_FILE' "${ING[@]}" --set web.tls.inCluster=true
lacks "Ingress + inCluster: no hub mount"       'mountPath: /etc/radar-hub/web-tls' "${ING[@]}" --set web.tls.inCluster=true
lacks "Ingress + inCluster existingSecret: none" 'HUB_WEB_TLS_CA_FILE' "${ING[@]}" --set web.tls.inCluster=true --set web.tls.existingSecret=mine
has   "selfSigned: hub gets the CA file"        'HUB_WEB_TLS_CA_FILE' "${SS[@]}"
lacks "no CA file without the web cert"        'HUB_WEB_TLS_CA_FILE'
lacks "no hub web-tls mount without the cert"   'mountPath: /etc/radar-hub/web-tls'
hub_has_no_key() { # the hub Deployment never references tls.key
  if render "$@" | awk '/^kind: Deployment/{d=0} /name: t-radar-hub-hub$/{d=1} d' | grep -q 'tls.key'; then
    printf '  FAIL  %-46s tls.key reaches the hub pod\n' "hub pod never gets tls.key"; fails=$((fails+1))
  else printf '  ok    %-46s absent\n' "hub pod never gets tls.key"; fi
}
hub_has_no_key "${SS[@]}"
hub_has_no_key "${SS[@]}" --set web.tls.existingSecret=mine
both=$(render "${SS[@]}" --set license.key=abc | grep -c 'mountPath: /etc/radar-hub')
if [ "$both" -ge 3 ]; then printf '  ok    %-46s %s\n' "license and web-tls mounts coexist" "$both mounts"
else printf '  FAIL  %-46s only %s mounts\n' "license and web-tls mounts coexist" "$both"; fails=$((fails+1)); fi
envis "trustByDefault is wired"                 HUB_ENROLLMENT_TRUST_BY_DEFAULT true --set enrollment.key=$EK --set enrollment.trustByDefault=true --set image.hub.tag=1.14.0
lacks "trustByDefault off by default"           'HUB_ENROLLMENT_TRUST_BY_DEFAULT' --set enrollment.key=$EK --set image.hub.tag=1.14.0
check "trustByDefault must be a bool"           refuse --set enrollment.key=$EK --set enrollment.trustByDefault=maybe --set image.hub.tag=1.14.0
envis "approval manual is wired"                HUB_ENROLLMENT_APPROVAL manual --set enrollment.key=$EK --set enrollment.approval=manual --set image.hub.tag=1.14.0
lacks "approval auto renders no env"            'HUB_ENROLLMENT_APPROVAL' --set enrollment.key=$EK --set enrollment.approval=auto --set image.hub.tag=1.14.0
lacks "approval off by default"                 'HUB_ENROLLMENT_APPROVAL' --set enrollment.key=$EK --set image.hub.tag=1.14.0
check "approval must be auto or manual"         refuse --set enrollment.key=$EK --set enrollment.approval=sometimes --set image.hub.tag=1.14.0
CRT_PEM=$'-----BEGIN CERTIFICATE-----\nMIIBfake\n-----END CERTIFICATE-----'
KEY_PEM=$'-----BEGIN PRIVATE KEY-----\nMIIBfake\n-----END PRIVATE KEY-----'
VAL=(--set-string "web.tls.certificate=$CRT_PEM" --set-string "web.tls.privateKey=$KEY_PEM")
b64() { printf %s "$1" | base64 | tr -d '\n'; }
has   "values: Secret holds the given cert"     "tls.crt: $(b64 "$CRT_PEM")" "${SS[@]}" "${VAL[@]}"
has   "values: Secret holds the given key"      "tls.key: $(b64 "$KEY_PEM")" "${SS[@]}" "${VAL[@]}"
has   "values: web pod mounts the chart Secret" 'secretName: "t-radar-hub-web-tls"' "${SS[@]}" "${VAL[@]}"
lacks "values: Secret is not marked keep"       'resource-policy' "${SS[@]}" "${VAL[@]}" --show-only templates/web-tls-secret.yaml
has   "values: web pod carries a checksum"      'checksum/web-tls: [0-9a-f]{64}' "${SS[@]}" "${VAL[@]}"
lacks "existingSecret beats values"             'name: t-radar-hub-web-tls' "${SS[@]}" "${VAL[@]}" --set web.tls.existingSecret=mine
has   "existingSecret beats values (mounted)"   'secretName: "mine"' "${SS[@]}" "${VAL[@]}" --set web.tls.existingSecret=mine
check "certificate without privateKey"          refuse "${SS[@]}" --set-string "web.tls.certificate=$CRT_PEM"
check "privateKey without certificate"          refuse "${SS[@]}" --set-string "web.tls.privateKey=$KEY_PEM"
check "certificate that is not PEM"             refuse "${SS[@]}" --set web.tls.certificate=abc --set web.tls.privateKey="$KEY_PEM"
check "values with selfSigned off render nothing" render "${VAL[@]}"
lacks "values with no TLS listener: no Secret"  'web-tls' "${VAL[@]}"
san() { # san <description> <expected SAN text> <extra args...>
  local desc="$1" want="$2"; shift 2
  local crt; crt=$(render "$@" | awk '/^  tls.crt:/{print $2; exit}' | base64 -d 2>/dev/null)
  if openssl x509 -noout -ext subjectAltName <<<"$crt" 2>/dev/null | grep -qF -- "$want"; then
    printf '  ok    %-46s %s\n' "$desc" "$want"
  else printf '  FAIL  %-46s SAN lacks %s\n' "$desc" "$want"; fails=$((fails+1)); fi
}
lacks "generated cert: no checksum annotation"  'checksum/web-tls' "${SS[@]}"
lacks "existingSecret: no checksum annotation"  'checksum/web-tls' "${SS[@]}" --set web.tls.existingSecret=mine
lacks "existingSecret beats values: no checksum" 'checksum/web-tls' "${SS[@]}" "${VAL[@]}" --set web.tls.existingSecret=mine
has   "values cert: checksum keeps podAnnotations" 'team: x' "${SS[@]}" "${VAL[@]}" --set web.podAnnotations.team=x
sum_val() { render "${SS[@]}" "$@" | awk '/checksum\/web-tls:/{print $2; exit}'; }
if [ "$(sum_val "${VAL[@]}")" = "$(sum_val "${VAL[@]}")" ] && [ "$(sum_val "${VAL[@]}")" != "$(sum_val --set-string "web.tls.certificate=$CRT_PEM"x --set-string "web.tls.privateKey=$KEY_PEM")" ]; then printf '  ok    %-46s %s\n' "values cert: checksum follows the value" "stable, changes with it"
else printf '  FAIL  %-46s\n' "values cert: checksum follows the value"; fails=$((fails+1)); fi
san "DNS host gets a DNS SAN"                   'DNS:radar.acme.example' "${SS[@]}" --set hub.publicURL=https://radar.acme.example:8443
san "IPv4 host gets an IP SAN"                  'IP Address:10.1.2.3' "${SS[@]}" --set hub.publicURL=https://10.1.2.3
san "IPv6 host gets an IP SAN"                  'IP Address:2001:DB8:0:0:0:0:0:5' "${SS[@]}" --set 'hub.publicURL=https://[2001:db8::5]:8443'
# A new token must restart the hub, or it keeps authenticating the old one.
# The pod checksum covers the chart Secret the inline token is written to.
sum_for() { render --set localCluster.id=$LC_ID "$@" --show-only templates/deployment-hub.yaml | awk '/checksum\/secret:/{print $2}'; }
if [ "$(sum_for --set localCluster.token=$LC_TOK)" != "$(sum_for --set localCluster.token=${LC_TOK%?}b)" ]; then
  printf '  ok    %-46s %s\n' "new inline token rolls the hub pod" "checksum changes"
else printf '  FAIL  %-46s checksum unchanged\n' "new inline token rolls the hub pod"; fails=$((fails+1)); fi

echo "the local cluster keeps its in-cluster listener behind an Ingress"
ING=(--set ingress.enabled=true --set 'ingress.hosts[0].host=x.example'
     --set 'ingress.hosts[0].paths[0].path=/' --set 'ingress.hosts[0].paths[0].pathType=Prefix')
INGLC=("${ING[@]}" --set localCluster.id=$LC_ID --set localCluster.token=$LC_TOK)
has   "Ingress + localCluster: web Service https" 'name: https' "${INGLC[@]}" --show-only templates/service.yaml
has   "Ingress + localCluster: pod listens on 8443" 'containerPort: 8443' "${INGLC[@]}" --show-only templates/deployment-web.yaml
envis "Ingress + localCluster: web serves TLS"   WEB_TLS_SELF_SIGNED true "${INGLC[@]}"
envis "Ingress + localCluster: in-cluster URL"   RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent "${INGLC[@]}"
envis "existingSecret alone keeps the URL too"   RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent "${ING[@]}" --set localCluster.id=$LC_ID --set localCluster.existingSecret=lc
lacks "Ingress + localCluster: public cert not skipped" 'name: RADAR_HUB_INSECURE_SKIP_VERIFY' "${INGLC[@]}"
lacks "Ingress + localCluster: readiness stays http" 'scheme: HTTPS' "${INGLC[@]}" --show-only templates/deployment-web.yaml
has   "Ingress + localCluster: Ingress targets http" 'number: 80$' "${INGLC[@]}" --show-only templates/ingress.yaml
lacks "Ingress + localCluster: not browser-only" 'name: RADAR_HUB_BROWSER_ONLY_URL' "${INGLC[@]}"
envis "Ingress + localCluster: origins are publicURL" HUB_ALLOWED_ORIGINS https://x.example "${INGLC[@]}"
INGIC=("${ING[@]}" --set web.tls.inCluster=true)
has   "Ingress + inCluster: web Service https"   'name: https' "${INGIC[@]}" --show-only templates/service.yaml
has   "Ingress + inCluster: pod listens on 8443" 'containerPort: 8443' "${INGIC[@]}" --show-only templates/deployment-web.yaml
envis "Ingress + inCluster: web serves TLS"      WEB_TLS_SELF_SIGNED true "${INGIC[@]}"
envis "Ingress + inCluster: in-cluster URL"      RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/agent "${INGIC[@]}"
lacks "Ingress + inCluster: public cert not skipped" 'name: RADAR_HUB_INSECURE_SKIP_VERIFY' "${INGIC[@]}"
lacks "Ingress + inCluster: readiness stays http" 'scheme: HTTPS' "${INGIC[@]}" --show-only templates/deployment-web.yaml
has   "Ingress + inCluster: Ingress targets http" 'number: 80$' "${INGIC[@]}" --show-only templates/ingress.yaml
check "web.tls.inClusterr (typo)"               refuse --set web.tls.inClusterr=true
ING=("${ING[@]}" --set web.tls.inCluster=false)
lacks "Ingress alone: no web Service https"      'name: https' "${ING[@]}" --show-only templates/service.yaml
lacks "Ingress alone: no 8443 listener"          'containerPort: 8443' "${ING[@]}" --show-only templates/deployment-web.yaml
lacks "Ingress alone: web serves no TLS"         'name: WEB_TLS_SELF_SIGNED' "${ING[@]}"
lacks "Ingress alone: no in-cluster URL"         'name: RADAR_HUB_IN_CLUSTER_AGENT_URL' "${ING[@]}"


echo "the licence reaches /etc/radar-hub either way"
has   "license.key lands in the chart Secret"   'license-key: "eyJtest"'       --set license.key=eyJtest
has   "license.key is mounted"                  'mountPath: /etc/radar-hub'    --set license.key=eyJtest
has   "license.key volume uses the chart Secret" 'secretName: "t-radar-hub-config"'   --set license.key=eyJtest
has   "existingSecret is mounted"               'mountPath: /etc/radar-hub'    --set license.existingSecret=my-lic
has   "existingSecret volume names that Secret" 'secretName: "my-lic"'         --set license.existingSecret=my-lic
lacks "existingSecret writes no key to the chart Secret" 'license-key:'        --set license.existingSecret=my-lic
lacks "no licence, no mount"                    'mountPath: /etc/radar-hub'

# The restart command in the install notes must name the Deployment that
# exists. The Deployment name is truncated to Kubernetes' limit; a notes line
# that rebuilds it from parts is not, and diverges exactly when names get long.
#
# `helm template` never renders NOTES.txt and `helm install --dry-run` prints
# it differently across Helm versions, so the notes are rendered through `tpl`
# from a scratch copy of the chart, inside a template shaped as YAML because
# Helm validates every rendered template as a manifest.
echo "install notes name the real hub Deployment"
scratch="$(mktemp -d)"; cp -R . "$scratch/chart"; cp templates/NOTES.txt "$scratch/chart/notes-copy.txt"
printf 'kind: NotesCheck\nnotes: |\n{{ tpl (.Files.Get "notes-copy.txt") . | indent 2 }}\n' > "$scratch/chart/templates/notes-rendered.yaml"
for rel in t a-release-name-long-enough-to-force-truncation-x50; do
  want="$(helm template "$rel" . "${BASE[@]}" --show-only templates/deployment-hub.yaml 2>/dev/null | awk '/^  name:/{print $2; exit}')"
  got="$(helm template "$rel" "$scratch/chart" "${BASE[@]}" --set license.existingSecret=x --show-only templates/notes-rendered.yaml 2>/dev/null | grep -oE 'rollout restart deploy/[^ ]+' | sed 's#.*deploy/##' | head -1)"
  if [ -n "$want" ] && [ "$want" = "$got" ]; then printf '  ok    %-46s %s\n' "release $rel" "$got"
  else printf '  FAIL  %-46s notes say %s, Deployment is %s\n' "release $rel" "${got:-nothing}" "${want:-nothing}"; fails=$((fails+1)); fi
done
echo "install notes for a localhost publicURL"
notes() { helm template t "$scratch/chart" "${BASE[@]}" "$@" --show-only templates/notes-rendered.yaml 2>/dev/null; }
note_has() { # note_has <description> <fixed string> <extra args...>
  local desc="$1" want="$2"; shift 2
  if notes "$@" | grep -qF -- "$want"; then printf '  ok    %-46s %s\n' "$desc" "$want"
  else printf '  FAIL  %-46s missing: %s\n' "$desc" "$want"; fails=$((fails+1)); fi
}
note_lacks() { # note_lacks <description> <fixed string> <extra args...>
  local desc="$1" bad="$2"; shift 2
  if notes "$@" | grep -qiF -- "$bad"; then printf '  FAIL  %-46s present but must not be: %s\n' "$desc" "$bad"; fails=$((fails+1))
  else printf '  ok    %-46s absent\n' "$desc"; fi
}
note_has   "port-forward on the URL's port"       'port-forward svc/t-radar-hub-web 8443:443' "${LH[@]}" "${SS[@]}"
note_has   "port-forward follows tlsPort"         'port-forward svc/t-radar-hub-web 8443:9443' "${LH[@]}" "${SS[@]}" --set service.web.tlsPort=9443
note_has   "port-forward on a custom URL port"    'port-forward svc/t-radar-hub-web 9443:443' --set hub.publicURL=https://localhost:9443 "${SS[@]}"
note_has   "http forwards to the http port"       'port-forward svc/t-radar-hub-web 18080:http' --set hub.publicURL=http://localhost:18080 "${SS[@]}"
note_has   "http with no port forwards 80"        'port-forward svc/t-radar-hub-web 80:http' --set hub.publicURL=http://localhost "${SS[@]}"
note_lacks "http has no certificate step"         'accept it once' --set hub.publicURL=http://localhost:18080 "${SS[@]}"
TOKEN=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=cid --set auth.oidc.clientSecret=s --set auth.oidc.clusterAccess=token --set auth.oidc.useRefreshToken=true)
note_has   "token on self-signed warns"           "WARNING: people's sign-ins reach clusters" "${TOKEN[@]}" "${SS[@]}"
note_lacks "token without self-signed: no warning" "sign-ins reach clusters" "${TOKEN[@]}"
note_lacks "self-signed without token: no warning" "sign-ins reach clusters" "${SS[@]}"
note_has   "no integrations key warns"            'WARNING: integrations (AWS, Google Cloud, Datadog, OpenObserve) are off'
note_lacks "inline key: no integrations warning"  'integrations (AWS' --set hub.integrations.key=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
note_lacks "Secret key: no integrations warning"  'integrations (AWS' --set hub.integrations.existingSecret=ik
note_has   "previousKey warns about older hubs"   'WARNING: hub.integrations.previousKey needs Radar Hub 1.18.0' --set hub.integrations.key=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef --set hub.integrations.previousKey=fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210
note_has   "previous Secret warns about older hubs" 'WARNING: hub.integrations.previousKey needs Radar Hub 1.18.0' --set hub.integrations.existingSecret=ik --set hub.integrations.previousKeyExistingSecret=ikp
note_lacks "no previous key: no older-hub warning" 'previousKey needs' --set hub.integrations.existingSecret=ik
note_has   "https keeps the certificate step"     'The certificate is self-signed' "${LH[@]}" "${SS[@]}"
# kubectl binds 127.0.0.1 and ::1 by default; any other IP must be named.
note_has   "port-forward binds 0.0.0.0"           'port-forward --address 0.0.0.0 svc/t-radar-hub-web 8443:443' --set hub.publicURL=https://0.0.0.0:8443 "${SS[@]}"
note_has   "port-forward binds ::"                'port-forward --address :: svc/t-radar-hub-web 8443:443' --set 'hub.publicURL=https://[::]:8443' "${SS[@]}"
note_has   "port-forward binds 127.0.0.2"         'port-forward --address 127.0.0.2 svc/t-radar-hub-web 8443:443' --set hub.publicURL=https://127.0.0.2:8443 "${SS[@]}"
note_lacks "no --address for localhost"           '--address' "${LH[@]}" "${SS[@]}"
note_lacks "no --address for *.localhost"         '--address' --set hub.publicURL=https://radar.localhost:8443 "${SS[@]}"
note_lacks "no --address for 127.0.0.1"           '--address' --set hub.publicURL=https://127.0.0.1:8443 "${SS[@]}"
note_lacks "no --address for [::1]"               '--address' --set 'hub.publicURL=https://[::1]:8443' "${SS[@]}"
note_has   "port-forward for [::1]"               'port-forward svc/t-radar-hub-web 8443:443' --set 'hub.publicURL=https://[::1]:8443' "${SS[@]}"
note_has   "port-forward defaults to 443"         'port-forward svc/t-radar-hub-web 443:443' --set hub.publicURL=https://127.0.0.1 "${SS[@]}"
note_has   "open the exact URL"                   'Then open https://localhost:9443.' --set hub.publicURL=https://localhost:9443 "${SS[@]}"
note_lacks "no port-forward for a public URL"     'port-forward' "${SS[@]}"
note_lacks "no port-forward behind an Ingress"    'port-forward' "${LH[@]}" "${ING[@]}"
note_lacks "notes never say one cluster"          'one cluster' "${LH[@]}" "${SS[@]}"
note_lacks "notes never say one cluster (local)"  'one cluster' "${LH[@]}" "${SS[@]}" --set localCluster.id=k3Fg-9pA_x1 --set localCluster.existingSecret=lc
echo "install notes for Cluster API join"
note_has   "names the controller Deployment"      'rollout status deploy/t-radar-hub-capi-keysync' "${CAJNS[@]}"
note_has   "names the watched namespaces"         'watching capi-a, capi-b.' "${CAJNS[@]}"
note_has   "says every namespace"                 'watching every namespace.' "${CAJALL[@]}"
note_lacks "nothing when off"                     'Cluster API join'
echo "install notes print the in-cluster agent address"
note_has "selfSigned"                    'wss://t-radar-hub-web.default.svc.cluster.local/agent' --set web.tls.selfSigned=true
note_has "Ingress + inCluster"           'wss://t-radar-hub-web.default.svc.cluster.local/agent' "${INGIC[@]}"
note_has "Ingress + localCluster"        'wss://t-radar-hub-web.default.svc.cluster.local/agent' "${INGLC[@]}"
note_has "fullnameOverride, tlsPort, clusterDomain" 'wss://rh-web.default.svc.c.internal:9443/agent' "${INGLC[@]}" --set fullnameOverride=rh --set service.web.tlsPort=9443 --set clusterDomain=c.internal
echo "install notes name the relayed token in token mode"
OIDC=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s --set auth.oidc.clusterAccess=token)
note_has   "ID token by default"                  'Relayed token: the ID token' "${OIDC[@]}"
note_has   "access token with its audience"       'Relayed token: the access token for audience kubernetes' "${OIDC[@]}" --set auth.oidc.clusterToken=access_token --set auth.oidc.clusterTokenAudience=kubernetes
note_lacks "no relayed token outside token mode"  'Relayed token' --set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s
if notes "${ING[@]}" | grep -qF "In-cluster agent address"; then printf '  FAIL  %-46s present but must not be\n' "no in-cluster address without a listener"; fails=$((fails+1))
else printf '  ok    %-46s absent\n' "no in-cluster address without a listener"; fi
# A path in hub.publicURL puts the whole hub under it. Every URL and route the
# chart builds has to carry it, and a URL with no path has to render as it
# always did.
echo "a path in hub.publicURL"
HP=(--set hub.publicURL=https://x.example/hub/)
OIDCP=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=c --set auth.oidc.clientSecret=s)
MCPP=("${OIDCP[@]}" --set auth.oidc.mcpOAuth.enabled=true)
INGH=(--set ingress.enabled=true --set 'ingress.hosts[0].host=x.example')
RT=(--set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw')
refuses() { # refuses <description> <fixed string in the error> <extra args...>
  local desc="$1" want="$2" out; shift 2
  out=$(helm template t . "${BASE[@]}" "$@" 2>&1)
  if [ $? -ne 0 ] && grep -qF -- "$want" <<<"$out"; then printf '  ok    %-46s %s\n' "$desc" refuse
  else printf '  FAIL  %-46s want a refusal saying: %s\n        got: %s\n' "$desc" "$want" "$(head -c 200 <<<"$out")"; fails=$((fails+1)); fi
}
envis "public URL drops the trailing slash"      RADAR_HUB_PUBLIC_URL https://x.example/hub "${HP[@]}"
envis "frontend URL carries the path"            HUB_FRONTEND_URL https://x.example/hub "${HP[@]}"
envis "allowed origins never carry the path"     HUB_ALLOWED_ORIGINS https://x.example "${HP[@]}"
envis "allowed origins keep the port"            HUB_ALLOWED_ORIGINS https://x.example:8443 --set hub.publicURL=https://x.example:8443/hub
envis "OIDC callback is under the path"          RADAR_HUB_OIDC_CALLBACK_URL https://x.example/hub/api/auth/oidc/callback "${HP[@]}" "${OIDCP[@]}"
envis "in-cluster agent URL is under the path"   RADAR_HUB_IN_CLUSTER_AGENT_URL wss://t-radar-hub-web.default.svc.cluster.local/hub/agent "${HP[@]}" --set web.tls.inCluster=true
envis "HUB_SELF_URL stays without the path"      HUB_SELF_URL http://t-radar-hub-hub.default.svc.cluster.local:8080 "${HP[@]}"
envis "web gets HUB_BASE_PATH"                   HUB_BASE_PATH /hub "${HP[@]}"
envis "nested path"                              HUB_BASE_PATH /tools/hub --set hub.publicURL=https://x.example/tools/hub
has   "web probes are under the path"            '^ +path: /hub/$' "${HP[@]}" --show-only templates/deployment-web.yaml
lacks "web probes leave / alone"                 '^ +path: /$' "${HP[@]}" --show-only templates/deployment-web.yaml
has   "hub probes stay on /healthz"              '^ +path: /healthz$' "${HP[@]}" --show-only templates/deployment-hub.yaml
has   "Ingress routes the path by default"       '^ +- path: /hub$' "${HP[@]}" "${INGH[@]}" --show-only templates/ingress.yaml
lacks "Ingress adds no metadata path without MCP" 'well-known' "${HP[@]}" "${INGH[@]}" "${OIDCP[@]}" --show-only templates/ingress.yaml
has   "Ingress + MCP: metadata path"             '^ +- path: /\.well-known/oauth-protected-resource/hub$' "${HP[@]}" "${INGH[@]}" "${MCPP[@]}" --show-only templates/ingress.yaml
has   "Ingress + MCP: metadata path for /mcp"    '^ +- path: /\.well-known/oauth-protected-resource/hub/mcp$' "${HP[@]}" "${INGH[@]}" "${MCPP[@]}" --show-only templates/ingress.yaml
lacks "Ingress: listed paths get nothing added"  '/hub|well-known' "${HP[@]}" "${ING[@]}" "${MCPP[@]}" --show-only templates/ingress.yaml
has   "HTTPRoute routes the path by default"     '^ +value: /hub$' "${HP[@]}" "${RT[@]}" --show-only templates/httproute.yaml
lacks "HTTPRoute adds no metadata path without MCP" 'well-known' "${HP[@]}" "${RT[@]}" "${OIDCP[@]}" --show-only templates/httproute.yaml
has   "HTTPRoute + MCP: metadata path"           '^ +value: /\.well-known/oauth-protected-resource/hub$' "${HP[@]}" "${RT[@]}" "${MCPP[@]}" --show-only templates/httproute.yaml
has   "HTTPRoute + MCP: metadata path for /mcp"  '^ +value: /\.well-known/oauth-protected-resource/hub/mcp$' "${HP[@]}" "${RT[@]}" "${MCPP[@]}" --show-only templates/httproute.yaml
lacks "HTTPRoute: custom rules replace the default" '/hub|well-known' "${HP[@]}" "${RT[@]}" "${MCPP[@]}" --show-only templates/httproute.yaml --set 'httpRoute.rules[0].backendRefs[0].name=mine' --set 'httpRoute.rules[0].backendRefs[0].port=80'
note_has   "notes print the URL to open"         'https://x.example/hub/' "${HP[@]}"
note_has   "notes print the OIDC callback"       'OIDC callback: https://x.example/hub/api/auth/oidc/callback' "${HP[@]}" "${OIDCP[@]}"
note_has   "notes print the in-cluster address"  'wss://t-radar-hub-web.default.svc.cluster.local/hub/agent' "${HP[@]}" --set web.tls.inCluster=true
note_has   "port-forward: open the path"         'Then open https://localhost:8443/hub/.' --set hub.publicURL=https://localhost:8443/hub "${SS[@]}"
note_lacks "notes never print a double slash"    'hub//' "${HP[@]}" "${OIDCP[@]}"
refuses "path + query"                           'hub.publicURL must stop after the path' --set 'hub.publicURL=https://x.example/hub?a=1'
refuses "path + fragment"                        'hub.publicURL must stop after the path' --set 'hub.publicURL=https://x.example/hub#a'
refuses "path + user name"                       'hub.publicURL must stop after the path' --set 'hub.publicURL=https://me@x.example/hub'
for url in 'https://x.example/hub$' 'https://x.example/my hub' 'https://x.example/h%75b' 'https://x.example/hub/../a' 'https://x.example/./hub' 'https://x.example/a//b'; do
  refuses "$url"                                 'has a path the hub cannot be served under' --set "hub.publicURL=$url"
done
refuses "listed Ingress path elsewhere"          'none of them routes /hub' "${HP[@]}" "${INGH[@]}" --set 'ingress.hosts[0].paths[0].path=/other' --set 'ingress.hosts[0].paths[0].pathType=Prefix'
refuses "listed Exact path at the hub's path"    'none of them routes /hub' "${HP[@]}" "${INGH[@]}" --set 'ingress.hosts[0].paths[0].path=/hub' --set 'ingress.hosts[0].paths[0].pathType=Exact'
check   "listed Prefix / covers the path"        render "${HP[@]}" "${ING[@]}"
check   "ImplementationSpecific is not judged"   render "${HP[@]}" "${INGH[@]}" --set 'ingress.hosts[0].paths[0].path=/other' --set 'ingress.hosts[0].paths[0].pathType=ImplementationSpecific'
refuses "callback URL outside the path"          'auth.oidc.callbackURL must be under /hub' "${HP[@]}" "${OIDCP[@]}" --set auth.oidc.callbackURL=https://x.example/api/auth/oidc/callback
check   "callback URL under the path"            render "${HP[@]}" "${OIDCP[@]}" --set auth.oidc.callbackURL=https://sso.example/hub/api/auth/oidc/callback
check   "callback URL from the pod environment"  render "${HP[@]}" "${OIDCP[@]}" --set 'auth.oidc.callbackURL=$(CALLBACK_URL)'

echo "a hub.publicURL with no path renders as written"
envis "trailing slash is passed on"              RADAR_HUB_PUBLIC_URL https://x.example/ --set hub.publicURL=https://x.example/
envis "trailing slash stays in the origins"      HUB_ALLOWED_ORIGINS https://x.example/ --set hub.publicURL=https://x.example/
envis "OIDC callback"                            RADAR_HUB_OIDC_CALLBACK_URL https://x.example/api/auth/oidc/callback "${OIDCP[@]}"
lacks "web gets no HUB_BASE_PATH"                'name: HUB_BASE_PATH'
lacks "no HUB_BASE_PATH for a trailing slash"    'name: HUB_BASE_PATH' --set hub.publicURL=https://x.example/
has   "web probes hit /"                         '^ +path: /$' --show-only templates/deployment-web.yaml
has   "Ingress without paths routes /"           '^ +- path: /$' "${INGH[@]}" --show-only templates/ingress.yaml
lacks "Ingress + MCP adds nothing"               'well-known' "${INGH[@]}" "${MCPP[@]}" --show-only templates/ingress.yaml
has   "HTTPRoute routes /"                       '^ +value: /$' "${RT[@]}" --show-only templates/httproute.yaml
lacks "HTTPRoute + MCP adds nothing"             'well-known' "${RT[@]}" "${MCPP[@]}" --show-only templates/httproute.yaml
check "a query is not judged"                    render --set 'hub.publicURL=https://x.example/?a=1'
check "a user name is not judged"                render --set 'hub.publicURL=https://me@x.example'
check "any listed Ingress path renders"          render "${INGH[@]}" --set 'ingress.hosts[0].paths[0].path=/other' --set 'ingress.hosts[0].paths[0].pathType=Exact'
check "any callback URL renders"                 render "${OIDCP[@]}" --set auth.oidc.callbackURL=https://other.example/cb
rm -rf "$scratch"

echo "MCP clients signing in through the hub"
# server=hub: the hub signs MCP clients in itself. "" and idp must render
# exactly what MCP sign-in rendered before the setting existed. The hub
# Deployment is compared because the bundled Postgres password is random.
MOS=("${OIDCP[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.server=hub --set image.hub.tag=1.18.1)
IDPALL=("${OIDCP[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.audience=c --set auth.oidc.mcpOAuth.requiredScope=mcp --set 'auth.oidc.mcpOAuth.scopes={openid}')
if [ "$(render "${IDPALL[@]}" --show-only templates/deployment-hub.yaml)" = "$(render "${IDPALL[@]}" --set auth.oidc.mcpOAuth.server=idp --show-only templates/deployment-hub.yaml)" ]; then printf '  ok    %-46s %s\n' "idp renders the same as the default" same
else printf '  FAIL  %-46s %s\n' "idp renders the same as the default" different; fails=$((fails+1)); fi
envis "hub: the hub is told"                     RADAR_HUB_MCP_OAUTH_SERVER hub "${MOS[@]}"
lacks "hub: no IdP MCP settings"                 'MCP_OAUTH_ENABLED|RADAR_HUB_MCP_OAUTH_(SCOPES|AUDIENCE|REQUIRED_SCOPE)|RADAR_HUB_MCP_TOKEN_EXCHANGE' "${MOS[@]}" --set auth.oidc.mcpOAuth.tokenExchange.audience=kube
lacks "default: the hub is not told"             'RADAR_HUB_MCP_OAUTH_SERVER' "${OIDCP[@]}" --set auth.oidc.mcpOAuth.enabled=true
refuses "hub + token exchange"                   'auth.oidc.mcpOAuth.tokenExchange only applies when MCP clients sign in at the identity provider' "${MOS[@]}" --set auth.oidc.clusterAccess=token --set auth.oidc.mcpOAuth.tokenExchange.strategy=rfc8693
refuses "hub + audience"                         'auth.oidc.mcpOAuth.audience only applies' "${MOS[@]}" --set auth.oidc.mcpOAuth.audience=c
refuses "hub + scopes"                           'auth.oidc.mcpOAuth.scopes only applies' "${MOS[@]}" --set 'auth.oidc.mcpOAuth.scopes={openid}'
refuses "hub + requiredScope"                    'auth.oidc.mcpOAuth.requiredScope only applies' "${MOS[@]}" --set auth.oidc.mcpOAuth.requiredScope=mcp
refuses "hub without refresh tokens"             'auth.oidc.mcpOAuth.server=hub needs auth.oidc.useRefreshToken=true' "${MOS[@]}" --set auth.oidc.useRefreshToken=false
refuses "hub on hub 1.18.0"                      'auth.oidc.mcpOAuth.server=hub needs radar-hub 1.18.1 or later' "${MOS[@]}" --set image.hub.tag=1.18.0
check   "hub on hub latest"                      render "${MOS[@]}" --set image.hub.tag=latest
check   "hub + Cluster API token audience"       render "${TOK[@]}" "${ANN[@]}" --set auth.oidc.mcpOAuth.enabled=true --set auth.oidc.mcpOAuth.server=hub --set image.hub.tag=1.18.1
check   "hub + per-cluster audiences"            render "${MOS[@]}" --set auth.oidc.clusterAccess=token --set auth.oidc.clusterAudiences.c1.audience=kube-a --set 'auth.oidc.clusterAudiences.c1.scopes={audience:server:client_id:kube-a}'
has   "Ingress + hub: authorization server path" '^ +- path: /\.well-known/oauth-authorization-server/hub/api/oauth$' "${HP[@]}" "${INGH[@]}" "${MOS[@]}" --show-only templates/ingress.yaml
has   "Ingress + hub: OpenID discovery path"     '^ +- path: /\.well-known/openid-configuration/hub/api/oauth$' "${HP[@]}" "${INGH[@]}" "${MOS[@]}" --show-only templates/ingress.yaml
lacks "Ingress + idp: no authorization server"   'oauth-authorization-server|openid-configuration' "${HP[@]}" "${INGH[@]}" "${MCPP[@]}" --show-only templates/ingress.yaml
lacks "Ingress + hub, no path: nothing added"    'well-known' "${INGH[@]}" "${MOS[@]}" --show-only templates/ingress.yaml
has   "HTTPRoute + hub: authorization server"    '^ +value: /\.well-known/oauth-authorization-server/hub/api/oauth$' "${HP[@]}" "${RT[@]}" "${MOS[@]}" --show-only templates/httproute.yaml
has   "HTTPRoute + hub: OpenID discovery path"   '^ +value: /\.well-known/openid-configuration/hub/api/oauth$' "${HP[@]}" "${RT[@]}" "${MOS[@]}" --show-only templates/httproute.yaml
lacks "HTTPRoute + hub, no path: nothing added"  'well-known' "${RT[@]}" "${MOS[@]}" --show-only templates/httproute.yaml

echo "white-label logos"
LOGO=iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==
envis "logo sets the file env"              RADAR_HUB_BRAND_LOGO_FILE /etc/radar-hub-branding/logo --set branding.logo=$LOGO
envis "logoDark sets its file env"          RADAR_HUB_BRAND_LOGO_DARK_FILE /etc/radar-hub-branding/logo-dark --set branding.logoDark=$LOGO
lacks "no logo env by default"              'RADAR_HUB_BRAND_LOGO' 
lacks "no branding ConfigMap by default"    'name: t-radar-hub-branding'
lacks "no branding checksum by default"     'checksum/branding'
has   "logo renders the ConfigMap"          'name: t-radar-hub-branding' --set branding.logo=$LOGO --show-only templates/configmap-branding.yaml
has   "logo is mounted"                     'mountPath: /etc/radar-hub-branding' --set branding.logo=$LOGO
has   "logo rolls the pod"                  'checksum/branding: [0-9a-f]{64}' --set branding.logo=$LOGO
check "logo without a license renders"      render --set branding.logo=$LOGO --set license.key=
# Two live renders, so the check holds whatever version Chart.yaml carries.
sum_a=$(render --set branding.logo=$LOGO | grep -E 'checksum/branding:' | awk '{print $2}')
sum_b=$(render --set branding.logo=${LOGO}AAAA | grep -E 'checksum/branding:' | awk '{print $2}')
if [ -n "$sum_a" ] && [ -n "$sum_b" ] && [ "$sum_a" != "$sum_b" ]; then printf '  ok    %-46s %s\n' "a new logo changes checksum/branding" changed
else printf '  FAIL  %-46s %s vs %s\n' "a new logo changes checksum/branding" "${sum_a:-none}" "${sum_b:-none}"; fails=$((fails+1)); fi
# Oversized logos go through a values file: a --set argument this long is
# over Linux's per-argument limit, so helm would never run and the "refuse"
# would be the failed exec. The chart's own message is checked too.
bigvalues() { # bigvalues <light bytes> <dark bytes> -> path of a values file
  local f="$scratch_logo/v-$1-$2.yaml"
  { echo "branding:"
    printf '  logo: "%s"\n' "$(head -c "$1" /dev/zero | base64 | tr -d '\n')"
    [ "$2" -gt 0 ] && printf '  logoDark: "%s"\n' "$(head -c "$2" /dev/zero | base64 | tr -d '\n')"
  } >"$f"
  echo "$f"
}
scratch_logo=$(mktemp -d)
refused_with() { # refused_with <description> <values file>
  local out; out=$(helm template t . "${BASE[@]}" -f "$2" 2>&1)
  if [ $? -ne 0 ] && grep -q 'together are larger than 256 KiB' <<<"$out"; then printf '  ok    %-46s %s\n' "$1" refuse
  else printf '  FAIL  %-46s want the chart size refusal, got: %s\n' "$1" "$(head -c 160 <<<"$out")"; fails=$((fails+1)); fi
}
check "logo of 256 KiB renders"             render -f "$(bigvalues 262144 0)"
check "logos of 128 + 128 KiB render"       render -f "$(bigvalues 131072 131072)"
refused_with "logo over 256 KiB is refused"        "$(bigvalues 262147 0)"
refused_with "logo + logoDark over 256 KiB refused" "$(bigvalues 131072 131075)"
rm -rf "$scratch_logo"
check "branding.logoo (typo) is refused"    refuse --set branding.logoo=$LOGO

echo "networkPolicy"
NP=(--set networkPolicy.enabled=true)
if render | grep -q 'kind: NetworkPolicy'; then
  printf '  FAIL  %-46s %s\n' "no NetworkPolicy by default" "rendered one"; fails=$((fails+1))
else printf '  ok    %-46s absent\n' "no NetworkPolicy by default"; fi
np_count=$(render "${NP[@]}" | grep -c '^kind: NetworkPolicy')
if [ "$np_count" -eq 3 ]; then printf '  ok    %-46s %s\n' "on: web, hub and Postgres policies" "$np_count"
else printf '  FAIL  %-46s %s policies\n' "on: web, hub and Postgres policies" "$np_count"; fails=$((fails+1)); fi
has   "on, empty web.from: web admits nothing"  '^  ingress: \[\]$' "${NP[@]}"
check "peer with a misspelled selector key"     refuse "${NP[@]}" --set-json 'networkPolicy.web.from=[{"namespaceSelector":{"matchLabel":{"a":"b"}}}]'
check "unknown peer field"                      refuse "${NP[@]}" --set-json 'networkPolicy.hub.from=[{"podSelectr":{}}]'
check "empty peer"                              refuse "${NP[@]}" --set-json 'networkPolicy.web.from=[{}]'
check "networkPolicy.webb (typo)"               refuse "${NP[@]}" --set-json 'networkPolicy.webb.from=[]'
check "enabled must be a bool"                  refuse --set-string networkPolicy.enabled=true
# helm upgrade --reuse-values from an older chart has no networkPolicy block.
check "no networkPolicy block (older values)"   render --set networkPolicy=null
ING=(--set ingress.enabled=true --set 'ingress.hosts[0].host=x.example' --set 'ingress.hosts[0].paths[0].path=/' --set 'ingress.hosts[0].paths[0].pathType=Prefix')
LISTED=(--set-json 'networkPolicy.web.from=[{"podSelector":{"matchLabels":{"app":"x"}}}]')
check "empty web.from + ingress"                refuse "${NP[@]}" "${ING[@]}"
check "empty web.from + httpRoute"              refuse "${NP[@]}" --set httpRoute.enabled=true --set 'httpRoute.parentRefs[0].name=gw'
check "empty web.from + LoadBalancer"           refuse "${NP[@]}" --set service.web.type=LoadBalancer
check "empty web.from + localCluster"           refuse "${NP[@]}" --set localCluster.id=abcdefghijk --set localCluster.token=rhc_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
check "listed web.from + ingress"               render "${NP[@]}" "${ING[@]}" "${LISTED[@]}"
check "empty web.from, port-forward only"       render "${NP[@]}" --set hub.publicURL=https://localhost:8443 --set web.tls.selfSigned=true
check "postgres.from + external database"       refuse "${NP[@]}" --set-json 'networkPolicy.postgres.from=[{"podSelector":{}}]' --set postgres.bundled.enabled=false --set postgres.external.existingSecret=db
check "istioAmbient must be a bool"             refuse "${NP[@]}" --set-string networkPolicy.istioAmbient=true
has   "istioAmbient: HBONE port 15008"          '^        - port: 15008$' "${NP[@]}" --set networkPolicy.istioAmbient=true
has   "istioAmbient: probe address"             'cidr: 169.254.7.127/32' "${NP[@]}" --set networkPolicy.istioAmbient=true
check "ipBlock and matchExpressions"            render "${NP[@]}" --set-json 'networkPolicy.web.from=[{"ipBlock":{"cidr":"10.0.0.0/8","except":["10.1.0.0/16"]}},{"podSelector":{"matchExpressions":[{"key":"app","operator":"In","values":["x"]}]}}]'

echo "secrets the chart generates"
OIDC=(--set auth.oidc.issuer=https://idp.example --set auth.oidc.clientID=radar-hub)
check "no cookie password set"                  render --set hub.cookiePassword=
has   "generated cookie password, 48 chars"     '^  cookie-password: "[A-Za-z0-9]{48}"$' --set hub.cookiePassword=
check "clientSecretGenerate"                    render "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true
has   "generated OIDC client Secret"            '^  client-secret: "[A-Za-z0-9]{48}"$' "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true
check "clientSecretGenerate + clientSecret"     refuse "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true --set auth.oidc.clientSecret=s
check "clientSecretGenerate + existingSecret"   refuse "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true --set auth.oidc.clientSecretExistingSecret=s
check "clientSecretGenerate without issuer"     refuse --set auth.oidc.clientSecretGenerate=true
check "issuer with no client secret source"     refuse "${OIDC[@]}"
# The hub's checksum/secret renders secret.yaml again. A value generated on
# each render would leave it stale, and the next upgrade would restart the hub.
sum_matches() { # sum_matches <description> <extra args...>
  local desc="$1"; shift
  local out
  if out=$(helm template t . "${BASE[@]}" "$@" 2>&1 | python3 tests/check-secret-checksum.py 2>&1); then
    printf '  ok    %-46s %s\n' "$desc" "matches"
  else
    printf '  FAIL  %-46s %s\n' "$desc" "$out"; fails=$((fails+1))
  fi
}
sum_matches "checksum, cookie password set"
sum_matches "checksum, generated cookie password"       --set hub.cookiePassword=
sum_matches "checksum, generated OIDC client secret"    "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true
sum_matches "checksum, both generated"                  --set hub.cookiePassword= "${OIDC[@]}" --set auth.oidc.clientSecretGenerate=true

echo
if [ $fails -eq 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; fi
exit $fails

