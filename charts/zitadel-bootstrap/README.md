# zitadel-bootstrap

![Version: 0.5.0](https://img.shields.io/badge/Version-0.5.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square)

Deploys [Zitadel](https://zitadel.com/) via ArgoCD: CNPG Postgres (static credentials, no Bitnami), standard username/password sign-in out of the box, and a single Gateway API HTTPRoute of this chart's own (not the upstream chart's native Gateway API support — see the design spec's "Ingress" section for why).

## Prerequisites

- CloudNativePG operator installed cluster-wide (see `cloudnative-pg-operator`).
- A Gateway API `Gateway` for `ingress.httpRoute.sharedGatewayName` (defaults to the shared `platform` Gateway in `kube-system`, same as `langfuse-bootstrap`/`agentgateway-bootstrap`) when `ingress.httpRoute.enabled: true`.
- The namespace `.Values.namespace` (default `zitadel-system`) must already exist before a *first-ever* `helm install` — this chart's own CNPG Secret/Cluster/HTTPRoute apply directly into it, and nothing in this chart creates it (ArgoCD's `CreateNamespace=true` only creates it for the *child* Application's own sync, one step later). `kubectl create namespace zitadel-system` once, or use `helm upgrade --install` against a cluster where a prior attempt already created it.
- Crossplane installed cluster-wide when `zitadelProvider.enabled: true` — this chart then installs the [provider-zitadel](https://marketplace.upbound.io/providers/loafoe/provider-zitadel) package itself, but a `zitadelProvider.credentials.secretName` Secret (service account key or PAT, minted from this chart's own Zitadel instance) must already exist in `.Values.namespace` before the `ProviderConfig` can authenticate.

## Credentials

`credentials.masterkey`, `credentials.postgresPassword`, `credentials.adminPassword`, and `credentials.sessionCookieSecret` are **static values, not generated at install time** — override every one of them for any real deployment. See the comments in `values.yaml` for generation commands. Never let these become templated/random: ArgoCD re-renders this chart via `helm template` on every sync, and a regenerated masterkey or password locks out the running instance.

None of these three values reach the upstream chart as plaintext in the ArgoCD `Application`'s own spec (which anyone with read access to `Application` objects — not just `Secret` objects — can see, e.g. via the ArgoCD UI's Manifest view). The masterkey is passed via `zitadel.masterkeySecretName` pointing at this chart's own `zitadel-credentials` Secret; the Postgres and admin passwords are injected via `env`/`secretKeyRef` (`ZITADEL_DATABASE_POSTGRES_USER_PASSWORD`, `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD` — Zitadel's own env-var override convention). The login-UI cookie key travels the same way: the value stays in this chart's `zitadel-credentials` Secret and only its *name* reaches the upstream chart (`login.sessionCookieSecretName`).

## Signing in

Default admin: `credentials.adminUsername` (default `zitadel-admin`) / `credentials.adminPassword`. The first login forces a password change (`PasswordChangeRequired: true`).

With `ingress.httpRoute.enabled: true`, sign in at `https://<ingress.httpRoute.host>.<environmentConfig.clusterFqdn>`.

With `ingress.httpRoute.enabled: false` (default), only the main API/console is reachable via port-forward — the split login v2 UI (a separate `zitadel-login` Service) needs its own origin to work correctly, which a single port-forward can't provide:

```bash
kubectl port-forward svc/zitadel 8080:8080 -n zitadel-system
```

Then browse to http://localhost:8080. For an actual local sign-in flow, enable `ingress.httpRoute.enabled` against a real (even if just local/dev) Gateway instead.

### The login UI in use is an instance feature, not a chart value

This chart always deploys the standalone login UI (`zitadel-login`, routed at
`/ui/v2/login`), but *which* UI an authorization request is redirected to is
decided by the instance feature `LoginV2`. While it is unset, ZITADEL falls back
to the deprecated login UI embedded in the API binary for every OIDC client that
does not opt in per-client (`OIDCClientLoginVersion`) — the login pods exist,
serve `/ui/v2/login` and simply never see traffic.

`loginV2.required` / `loginV2.baseUri` (defaults `true` / `/ui/v2/login`) are
rendered into `zitadel.configmapConfig.DefaultInstance.Features.LoginV2`, which
ZITADEL only reads **while creating the instance** (setup Job, `FirstInstance`
step; the step is recorded as done and never re-runs). So:

- **new install**: nothing to do, the first login already uses the new UI;
- **existing install**: set the feature once through the Admin API (needs
  `iam.feature.write`, i.e. `IAM_OWNER`):

```bash
curl -s -X PUT https://<zitadel-host>/v2/features/instance \
  -H "Authorization: Bearer $PAT" \
  -H "Content-Type: application/json" \
  -d '{"loginV2":{"required":true,"baseUri":"/ui/v2/login"}}'
```

Check what is actually in effect (state lives in the database, not in this
chart, so it also has to be re-applied after a restore into a fresh instance):

```bash
curl -s https://<zitadel-host>/v2/features/instance -H "Authorization: Bearer $PAT"
# "loginV2":{"required":true,"baseUri":"/ui/v2/login","source":"SOURCE_INSTANCE"}
```

Revert with `{"loginV2":{"required":false}}` — every app then falls back to its
own `OIDCClientLoginVersion` preference.

### Cookie signing key

`credentials.sessionCookieSecret` (32+ random bytes, `openssl rand -base64 32`)
is rendered as `ZITADEL_SESSION_COOKIE_SECRET` into this chart's own
`zitadel-credentials` Secret and pointed at from the upstream chart's
`login.sessionCookieSecretName`. Without it ZITADEL derives the key from its API
credential and logs a deprecation warning; rotating that credential then signs
every user out of the login UI. Rotation of this value has the same effect, so
treat it as static. With `credentials.existingSecret: true` the key must live in
the adopted Secret and `login.sessionCookieSecretName` must name it.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| argoProject | string | `"default"` |  |
| credentials.adminPassword | string | `"changeme-Admin-Password1!"` |  |
| credentials.adminUsername | string | `"zitadel-admin"` |  |
| credentials.existingSecret | bool | `false` |  |
| credentials.masterkey | string | `"changeme-please-override-32bytes"` |  |
| credentials.postgresPassword | string | `"changeme-postgres-password-please-override"` |  |
| credentials.sessionCookieSecret | string | `""` | Login UI session cookie signing key (32+ random bytes, `openssl rand -base64 32`). Empty keeps ZITADEL's derived-key fallback. |
| database.barmanBackup.bucketName | string | `""` |  |
| database.barmanBackup.compression | string | `"gzip"` |  |
| database.barmanBackup.credentialsSecretRef.accessKeyIdKey | string | `"ACCESS_KEY_ID"` |  |
| database.barmanBackup.credentialsSecretRef.name | string | `""` |  |
| database.barmanBackup.credentialsSecretRef.secretAccessKeyKey | string | `"ACCESS_SECRET_KEY"` |  |
| database.barmanBackup.destinationPath | string | `""` |  |
| database.barmanBackup.enabled | bool | `false` |  |
| database.barmanBackup.endpointURL | string | `""` |  |
| database.barmanBackup.retentionDays | int | `7` |  |
| database.barmanBackup.schedule | string | `"0 0 0 * * *"` |  |
| database.barmanBackup.serverName | string | `""` |  |
| database.clusterName | string | `""` |  |
| database.databaseName | string | `"zitadel"` |  |
| database.instances | int | `1` |  |
| database.podDisruptionBudget.enabled | bool | `false` |  |
| database.podDisruptionBudget.minAvailable | int | `1` |  |
| database.resources.limits.memory | string | `"512Mi"` |  |
| database.resources.requests.cpu | string | `"50m"` |  |
| database.resources.requests.memory | string | `"128Mi"` |  |
| database.storage.size | string | `"5Gi"` |  |
| database.storage.storageClass | string | `""` |  |
| environmentConfig.accountId | string | `""` |  |
| environmentConfig.clusterFqdn | string | `""` |  |
| environmentConfig.managedBy | string | `""` |  |
| environmentConfig.owner | string | `""` |  |
| environmentConfig.region | string | `""` |  |
| environmentConfig.resourcePrefix | string | `""` |  |
| firstInstance.orgName | string | `"ZITADEL"` |  |
| ingress.httpRoute.enabled | bool | `false` |  |
| ingress.httpRoute.host | string | `"zitadel"` |  |
| ingress.httpRoute.sharedGatewayName | string | `"platform"` |  |
| ingress.httpRoute.sharedGatewayNamespace | string | `"kube-system"` |  |
| login.sessionCookieSecretName | string | `""` | Existing Secret (key `ZITADEL_SESSION_COOKIE_SECRET`) holding the login UI cookie signing key. Empty = the chart's own `zitadel-credentials`. |
| loginV2.baseUri | string | `"/ui/v2/login"` | Base URI the API redirects logins to. |
| loginV2.required | bool | `true` | Require the login v2 UI for every application. Instance feature: only applied while the instance is created. |
| namespace | string | `"zitadel-system"` |  |
| workloads.login.probes.failureThreshold | int | `6` |  |
| workloads.login.probes.periodSeconds | int | `10` |  |
| workloads.login.replicaCount | int | `2` |  |
| workloads.login.resources.limits.memory | string | `"768Mi"` |  |
| workloads.login.resources.requests.cpu | string | `"50m"` |  |
| workloads.login.resources.requests.memory | string | `"256Mi"` |  |
| workloads.zitadel.probes.failureThreshold | int | `6` |  |
| workloads.zitadel.probes.periodSeconds | int | `10` |  |
| workloads.zitadel.replicaCount | int | `2` |  |
| workloads.zitadel.resources.limits.memory | string | `"1Gi"` |  |
| workloads.zitadel.resources.requests.cpu | string | `"100m"` |  |
| workloads.zitadel.resources.requests.memory | string | `"256Mi"` |  |
| zitadelChart.repoURL | string | `"https://charts.zitadel.com"` |  |
| zitadelChart.version | string | `"10.5.0"` |  |
| zitadelProvider.credentials.authType | string | `"ServiceAccount"` |  |
| zitadelProvider.credentials.keyFileKey | string | `"key.json"` |  |
| zitadelProvider.credentials.secretName | string | `"zitadel-provider-credentials"` |  |
| zitadelProvider.credentials.tokenKey | string | `"token"` |  |
| zitadelProvider.enabled | bool | `false` |  |
| zitadelProvider.insecure | bool | `false` |  |
| zitadelProvider.insecureSkipTLSVerify | bool | `false` |  |
| zitadelProvider.organizationID | string | `""` |  |
| zitadelProvider.package | string | `"xpkg.upbound.io/loafoe/provider-zitadel"` |  |
| zitadelProvider.tag | string | `"v0.4.1"` |  |
| zitadelProvider.url | string | `""` |  |
