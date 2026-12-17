# otlp-gateway

![Version: 0.64.0](https://img.shields.io/badge/Version-0.64.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square)

OTLP gateway is a reference implementation which creates a single otlphttp endpoint that proxies Loki, Tempo and Mimir OTLP endpoints
It supports authentication and authorization using both static and JWT tokens and tokens through the [caddy-token](https://github.com/loafoe/caddy-token) plugin.

## Prerequisites

- [Gateway API](https://gateway-api.sigs.k8s.io/) CRDs and a `Gateway` for `httpRoute.sharedGatewayName`/`httpRoute.sharedGatewayNamespace` when `httpRoute.enabled: true` (the default ingress path).
- [cert-manager](https://cert-manager.io/) when `loadbalancer.enabled: true` or `ingress.enabled: true`, with a `ClusterIssuer` named `letsencrypt-prod` already present — this chart's `Certificate` references that name directly and never creates the issuer itself.
- Prometheus Operator CRDs (`monitoring.coreos.com`) when `serviceMonitor.enabled: true`.
- A Vertical Pod Autoscaler installation when `vpa.enabled: true`.
- A SPIFFE Workload API socket (e.g. the SPIRE CSI driver) when `authn.spiffe.enabled: true`.

## Scripts

### Adding signing key

To support signing keys we add a secret with a key string that will be used to verify signed API keys. You can use the provided script or create the secret manually:

**Using the script (recommended):**
```shell
./scripts/provision_signing_key.sh
```

**Manual creation:**
```shell
kubectl create secret generic otlp-gateway-signing-key --from-literal=key=Secr3TKeyH3re
```

### Adding client CA certificate

To support client certificate authentication, you need to provide a trusted CA certificate. Use the provided script to create or update the client CA secret:

```shell
./scripts/upsert_client_ca.sh /path/to/ca-chain.crt
```

This script will:
- Create the `otlp-gateway-client-ca` secret in the `otlp-gateway` namespace
- Store the CA certificate chain with key `client_ca.pem`
- Update existing secrets or create new ones as needed
- Verify the certificate format after creation/update

**Configuration:**
Enable client certificate authentication in your values.yaml:
```yaml
authn:
  client_ca:
    enabled: true
    secret: otlp-gateway-client-ca
    # Authentication mode options:
    # - request: Request client cert but don't verify
    # - require: Require client cert but don't verify
    # - verify_if_given: Verify client cert if provided (default)
    # - require_and_verify: Require and verify client cert
    mode: verify_if_given
```

### Mirroring metrics traffic

`/v1/metrics` requests can optionally be mirrored to a secondary destination (e.g. an
`alloy-otlp-relay` instance) via the [caddy-mirror](https://github.com/loafoe/caddy-mirror)
plugin, bundled in `caddy.container.image` from `v1.2.0` onward. Mirrored requests never affect
the primary request: mirror responses are discarded, and on error the client still only ever
sees mimir's response. Normal (non-mirrored) traffic is unaffected either way.

```yaml
mimir:
  mirror:
    enabled: true
    destination: alloy-otlp-relay.alloy-long-term.svc.cluster.local:4318
    samplePercent: 100
```

### Upstream keep-alive idle timeout

`caddy.upstream.keepAlive` (default `30s`) bounds how long Caddy keeps an idle
keep-alive connection to the Loki/Mimir/Tempo/pyroscope/ruler/prometheus
upstreams open before closing it, on every `reverse_proxy` directive
(including the mirror transport's primary connection, via `caddy-mirror`
`v0.1.3`+). It must stay below the upstream's own idle-connection timeout —
many servers, including OTel collector HTTP receivers, default to around a
minute — otherwise Caddy can reuse a pooled connection the instant after the
upstream has already closed its end, which otherwise surfaces as a rare,
self-healing 502 with `read: connection reset by peer`. Set to `""` to fall
back to Caddy's own default (`2m`).

### SPIFFE identity retry at startup

`caddy-token` `v1.5.0`+ retries the initial SPIFFE Workload API JWT bundle
fetch (used by `authn.spiffe.enabled`) for up to a minute instead of failing
Caddy's startup outright. Right after a pod starts — especially right after
a config change rolls all replicas at once — the SPIRE agent's registration
entry for `otlp-gateway`'s SPIFFE ID can take a few seconds to propagate;
without the retry, Caddy exited with `PermissionDenied: no identity issued`
and relied on Kubernetes restarting the container to pick up the
by-then-issued identity.

### Per-tenant metrics

`caddy.container.image` v1.3.0 adds per-tenant activity metrics to
[caddy-token](https://github.com/loafoe/caddy-token): once a tenant is resolved via
`X-Scope-OrgID`, `caddytoken_tenant_requests_total`, `_request_bytes_total` and
`_response_bytes_total` (labeled by tenant/path/method/code) are added to the existing
`/metrics` endpoint on port 2020, alongside Caddy's own `caddy_http_*` series. Enabled by
default via `authn.metrics.enabled`.

Set `serviceMonitor.enabled: false` to skip creating a ServiceMonitor if the Prometheus
Operator CRDs aren't installed, or add `serviceMonitor.labels` if your Prometheus's
`serviceMonitorSelector` requires specific labels (e.g. `{release: kube-prometheus-stack}`).

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| authn.clientCa.debug | bool | `false` |  |
| authn.clientCa.enabled | bool | `false` |  |
| authn.clientCa.mode | string | `"verify_if_given"` |  |
| authn.clientCa.secret | string | `"otlp-gateway-client-ca"` |  |
| authn.injectOrgHeader | bool | `true` |  |
| authn.metrics.enabled | bool | `true` |  |
| authn.oidc.enabled | bool | `false` |  |
| authn.oidc.issuer | string | `"https://issuer.obs-us-east-ct.hsp.philips.com"` |  |
| authn.signedTokens.enabled | bool | `true` |  |
| authn.signedTokens.secret | string | `"otlp-gateway-signing-key"` |  |
| authn.spiffe.allowedIds | list | `[]` |  |
| authn.spiffe.debug | bool | `false` |  |
| authn.spiffe.defaultOrg | string | `"anonymous"` |  |
| authn.spiffe.enabled | bool | `false` |  |
| authn.spiffe.trustDomains | list | `[]` |  |
| authn.spiffe.workloadSocket | string | `"unix:///run/spire/sockets/spire-agent.sock"` |  |
| authn.staticTokens.enabled | bool | `false` |  |
| authn.staticTokens.secret | string | `"otlp-gateway-static-tokens"` |  |
| autoscaling.enabled | bool | `false` |  |
| autoscaling.maxReplicas | int | `5` |  |
| autoscaling.minReplicas | int | `2` |  |
| autoscaling.targetCPUUtilizationPercentage | int | `80` |  |
| autoscaling.targetMemoryUtilizationPercentage | int | `80` |  |
| billing.enabled | bool | `false` |  |
| billing.tenantMapperUrl | string | `"http://tenant-mapper.starlift-observability.svc.cluster.local"` |  |
| caddy.container.image | string | `"ghcr.io/loafoe/caddy-token:v1.5.0"` |  |
| caddy.payloadsize.enabled | bool | `false` |  |
| caddy.upstream.keepAlive | string | `"30s"` | How long Caddy keeps an idle keep-alive connection to upstreams (mimir, loki, tempo, pyroscope, ruler, prometheus) open before closing it. Must be kept lower than the upstream's own idle timeout (e.g. an OTel collector's HTTP receiver defaults to 60s), otherwise Caddy can reuse a pooled connection the instant after the upstream has already closed its end, surfacing as a 502 with "read: connection reset by peer". |
| cors.allowCredentials | bool | `false` |  |
| cors.allowedHeaders[0] | string | `"Authorization"` |  |
| cors.allowedHeaders[1] | string | `"Content-Type"` |  |
| cors.allowedHeaders[2] | string | `"X-Api-Key"` |  |
| cors.allowedHeaders[3] | string | `"X-Id-Token"` |  |
| cors.allowedMethods[0] | string | `"GET"` |  |
| cors.allowedMethods[1] | string | `"POST"` |  |
| cors.allowedMethods[2] | string | `"PUT"` |  |
| cors.allowedMethods[3] | string | `"DELETE"` |  |
| cors.allowedMethods[4] | string | `"OPTIONS"` |  |
| cors.allowedOrigins | list | `[]` |  |
| cors.enabled | bool | `false` |  |
| cors.maxAge | int | `86400` |  |
| environmentConfig.clusterFqdn | string | `""` |  |
| environmentConfig.customFqdn | string | `""` |  |
| environmentConfig.host | string | `"otlp-gateway"` |  |
| environmentConfig.managedBy | string | `""` |  |
| environmentConfig.owner | string | `""` |  |
| environmentConfig.region | string | `""` |  |
| httpRoute.enabled | bool | `false` |  |
| httpRoute.gateway.name | string | `"platform"` |  |
| httpRoute.gateway.namespace | string | `"kube-system"` |  |
| ingress.enabled | bool | `true` |  |
| loadbalancer.enabled | bool | `false` |  |
| log.level | string | `"error"` |  |
| log.suppressHealthChecks | bool | `true` |  |
| loki.enabled | bool | `true` |  |
| loki.mirror.destination | string | `""` | Mirror destination for /v1/logs requests, e.g. a bare host:port (alloy-otlp-relay.alloy-long-term.svc.cluster.local:4318) or a full URL. The mirror receives the request after the rewrite to /otlp/v1/logs, i.e. on that path. |
| loki.mirror.enabled | bool | `false` |  |
| loki.mirror.maxBodySize | string | `""` | Max request body size forwarded to the mirror. Requests over this size still reach loki in full; the mirror receives them without a body. Empty uses the plugin default. |
| loki.mirror.samplePercent | string | `""` | Percentage of requests to mirror (0-100). Omit/empty mirrors 100%. |
| loki.mirror.timeout | string | `""` | Timeout for the mirror request. Caddy default is 5s if left empty. |
| loki.pathPrefix | string | `"/v1/logs"` |  |
| loki.service | string | `"loki-gateway.loki-system.svc.cluster.local:80"` |  |
| mimir.enabled | bool | `true` |  |
| mimir.mirror.destination | string | `""` | Mirror destination for /v1/metrics requests, e.g. a bare host:port (alloy-otlp-relay.alloy-long-term.svc.cluster.local:4318) or a full URL. |
| mimir.mirror.enabled | bool | `false` |  |
| mimir.mirror.maxBodySize | string | `""` | Max request body size forwarded to the mirror. Requests over this size still reach mimir in full; the mirror receives them without a body. Empty uses the plugin default. |
| mimir.mirror.samplePercent | string | `""` | Percentage of requests to mirror (0-100). Omit/empty mirrors 100%. |
| mimir.mirror.timeout | string | `""` | Timeout for the mirror request. Caddy default is 5s if left empty. |
| mimir.pathPrefix | string | `"/v1/metrics"` |  |
| mimir.service | string | `"mimir-gateway.mimir-system.svc.cluster.local:80"` |  |
| podDisruptionBudget.enabled | bool | `false` |  |
| prometheus.enabled | bool | `false` |  |
| prometheus.pathPrefix | string | `"/prometheus/v1/metrics"` |  |
| prometheus.service | string | `"kps-prometheus.prometheus.svc.cluster.local:9090"` |  |
| pyroscope.enabled | bool | `false` |  |
| pyroscope.pathPrefix | string | `"/v1/profiles"` |  |
| pyroscope.service | string | `"pyroscope.pyroscope-system.svc.cluster.local:4040"` |  |
| replicas | int | `3` |  |
| ruler.enabled | bool | `true` |  |
| ruler.pathPrefix | string | `"/ruler"` |  |
| ruler.service | string | `"mimir-ruler.mimir-system.svc.cluster.local:8080"` |  |
| serviceMonitor.enabled | bool | `true` |  |
| serviceMonitor.interval | string | `"30s"` |  |
| serviceMonitor.labels | object | `{}` |  |
| serviceMonitor.namespace | string | `""` |  |
| serviceMonitor.scrapeTimeout | string | `"10s"` |  |
| tempo.enabled | bool | `true` |  |
| tempo.pathPrefix | string | `"/v1/traces"` |  |
| tempo.service | string | `"tempo-gateway.tempo-system.svc.cluster.local:80"` |  |
| topologySpreadConstraints.enabled | bool | `false` |  |
| topologySpreadConstraints.hostnameMaxSkew | int | `1` |  |
| topologySpreadConstraints.maxSkew | int | `1` |  |
| topologySpreadConstraints.whenUnsatisfiable | string | `"DoNotSchedule"` |  |
| useCustomFqdn | bool | `true` |  |
| vpa.enabled | bool | `true` |  |
| vpa.inPlaceResize | bool | `false` |  |
| vpa.maxAllowed.cpu | int | `1` |  |
| vpa.maxAllowed.memory | string | `"512Mi"` |  |
| vpa.minAllowed.cpu | string | `"10m"` |  |
| vpa.minAllowed.memory | string | `"32Mi"` |  |
| vpa.minReplicas | int | `3` |  |
| vpa.updateMode | string | `"InPlaceOrRecreate"` |  |

----------------------------------------------
Autogenerated from chart metadata using [helm-docs v1.14.2](https://github.com/norwoodj/helm-docs/releases/v1.14.2)
