# grafana

![Version: 0.81.44](https://img.shields.io/badge/Version-0.81.44-informational?style=flat-square)

Deploys Grafana to a cluster

## Prerequisites

- [CloudNativePG operator](../cloudnative-pg-operator) installed cluster-wide when `database.cnpg: true` (default) — this chart creates a CNPG `Cluster` directly. Set it to `false` only when pointing at an already-provisioned external Postgres.
- Crossplane with the `provider-gf`/`provider-orgmapper` packages installed when `crossplaneProviders.gf.enabled`/`crossplaneProviders.orgmapper.enabled` are true (both default `true`) — this chart creates their `ProviderConfig`s and depends on the CRDs those providers register.
- A Gateway API `Gateway` for `grafana.httpRoute.sharedGatewayName`/`grafana.httpRoute.sharedGatewayNamespace` when `grafana.httpRoute.enabled: true`.

## SSO configuration

By default this app is configured for SSO. It expects the SSO credentials to be available in the `grafana-sso-creds`
secret in the same namespace as the app. The secret should have the following fields:

- `clientId`: The client ID for the SSO application
- `clientSecret`: The client secret for the SSO application
- `issuerUrl`: The URL of the SSO issuer

### Provisioning `grafana-sso-creds` via the Dex Provider Client CR

This chart does **not** create the `grafana-sso-creds` secret itself — Dex (`dex-issuer`) and its
Crossplane connector-management plane (`provider-dex`) typically run on a separate **hub** cluster,
not on the cluster where this Grafana is deployed. There is no cross-cluster automation for this
yet, so the OAuth2 client must be registered against Dex manually and its credentials copied to
this cluster by hand. Steps:

1. **On the hub cluster** running `dex-issuer`/`provider-dex`, pick (or create) a namespace that
   already has a `ProviderConfig` (`dex.crossplane.io/v1alpha1`) pointing at that Dex instance —
   see `dex-issuer`'s `provider.providerConfigNamespaces` value. If none of the existing
   `ProviderConfig`s live in a namespace you can use, add one there (mirroring
   `dex-issuer/templates/providerconfig-dex.yaml`) rather than creating it in this chart, since
   this chart has no visibility into the hub cluster's PKI/endpoint.

2. **On the hub cluster**, create a `Client` CR (`oauth.dex.crossplane.io/v1`) for this Grafana
   instance, writing its connection secret to a throwaway name in that namespace:

   ```yaml
   apiVersion: oauth.dex.crossplane.io/v1
   kind: Client
   metadata:
     name: grafana-<cluster-name>       # unique per Grafana instance across the hub
     namespace: <namespace-with-providerconfig>
   spec:
     forProvider:
       id: grafana-<cluster-name>
       name: "Grafana (<cluster-name>)"
       redirectURIs:
         - https://<grafana-host>/login/generic_oauth   # e.g. gf.<clusterFqdn>
     providerConfigRef:
       kind: ProviderConfig
       name: default
     writeConnectionSecretToRef:
       name: grafana-<cluster-name>-sso-creds
   ```

   Once `Ready`/`Synced`, this produces a secret with `clientId`, `clientSecret`, and `issuerUrl`
   keys — exactly the shape `grafana-sso-creds` needs.

3. **Copy the resulting secret to this cluster** into the same namespace as the Grafana release,
   named `grafana-sso-creds`:

   ```sh
   kubectl --context <hub-context> get secret grafana-<cluster-name>-sso-creds \
     -n <namespace-with-providerconfig> -o json \
     | jq '{apiVersion,kind,type,data,metadata:{name:"grafana-sso-creds",namespace:"<release-namespace>"}}' \
     | kubectl --context <spoke-context> apply -f -
   ```

   Re-run this whenever the client secret is rotated (the `Client` CR's `spec.forProvider.secret`
   is empty by default, so Dex generates and keeps a stable secret — this only needs to be redone
   if the `Client` CR itself is recreated).

4. Set `grafana.ssoAuthEnabled: true` in this chart's values once the secret exists, then sync.

If you're deploying to a cluster where Dex and Grafana genuinely run side-by-side (uncommon), the
same `ProviderConfig`/`Client` pattern applies — just create both CRs locally instead of on a
separate hub.

### SSO Group to Role Mapping

The following SSO configuration maps OIDC groups to Grafana roles:

| Configuration | Value | Description |
|---|---|---|
| role_attribute_path | contains(join(' ', groups), 'grafana-superadmins') && 'GrafanaAdmin' \|\| contains(join(' ', groups), 'grafana-admins') && 'Admin' \|\| contains(join(' ', groups), 'grafana-editors') && 'Editor' \|\| contains(join(' ', groups), 'grafana-viewers') && 'Viewer' \|\| 'None' | JMESPath expression mapping OIDC groups to Grafana roles |
| login_attribute_path | email | Extract login/username from OIDC claims |
| email_attribute_path | email | Extract email from OIDC claims |

**Required OIDC Groups:**
- grafana-superadmins - Maps to GrafanaAdmin role
- grafana-admins - Maps to Admin role
- grafana-editors - Maps to Editor role
- grafana-viewers - Maps to Viewer role

Users not in any of these groups will have the 'None' role and no access.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| argocd.namespace | string | `"argocd"` |  |
| argocd.project | string | `"default"` |  |
| crossplaneProviders.cascadeDelete | bool | `false` |  |
| crossplaneProviders.gf.datasources | list | `[]` |  |
| crossplaneProviders.gf.debug | bool | `false` |  |
| crossplaneProviders.gf.enabled | bool | `true` |  |
| crossplaneProviders.gf.tag | string | `"v0.12.2"` |  |
| crossplaneProviders.orgmapper.debug | bool | `false` |  |
| crossplaneProviders.orgmapper.enabled | bool | `true` |  |
| crossplaneProviders.orgmapper.tag | string | `"v0.9.0"` |  |
| database.barmanBackup.bucketName | string | `""` |  |
| database.barmanBackup.bucketPrefix | string | `""` |  |
| database.barmanBackup.compression | string | `"gzip"` |  |
| database.barmanBackup.credentialsSecretRef.accessKeyIdKey | string | `"ACCESS_KEY_ID"` |  |
| database.barmanBackup.credentialsSecretRef.name | string | `""` |  |
| database.barmanBackup.credentialsSecretRef.secretAccessKeyKey | string | `"ACCESS_SECRET_KEY"` |  |
| database.barmanBackup.enabled | bool | `false` |  |
| database.barmanBackup.endpointURL | string | `""` |  |
| database.barmanBackup.maxParallel | int | `0` |  |
| database.barmanBackup.retentionDays | int | `7` |  |
| database.barmanBackup.scheduleBaseBackup | string | `""` |  |
| database.barmanBackup.serverName | string | `""` |  |
| database.cnpg | bool | `true` |  |
| database.engineVersion | string | `""` |  |
| database.restoreFromBarman.enabled | bool | `false` |  |
| database.restoreFromBarman.sourceIdentifier | string | `""` |  |
| database.restoreFromBarman.targetTime | string | `""` |  |
| database.restoreFromSnapshot | bool | `false` |  |
| database.restoreFromVolumeSnapshot.enabled | bool | `false` |  |
| database.restoreFromVolumeSnapshot.sourceIdentifier | string | `""` |  |
| database.restoreFromVolumeSnapshot.storageClassName | string | `""` |  |
| database.snapshotId | string | `"grafana-202501201706"` |  |
| database.snapshots.enabled | bool | `false` |  |
| database.snapshots.snapshotClassName | string | `""` |  |
| database.snapshots.storageClassName | string | `""` |  |
| database.storageClassName | string | `""` |  |
| datasources.gatewayUrl | string | `"http://datasource-gateway.otlp-gateway.svc.cluster.local"` |  |
| datasources.loki.enabled | bool | `false` |  |
| datasources.mimir.enabled | bool | `false` |  |
| datasources.tempo.enabled | bool | `false` |  |
| environmentConfig.clusterFqdn | string | `""` |  |
| environmentConfig.customFqdn | string | `""` |  |
| environmentConfig.managedBy | string | `""` |  |
| environmentConfig.owner | string | `""` |  |
| environmentConfig.resourcePrefix | string | `""` |  |
| grafana.authProxy.autoSignUp | bool | `true` |  |
| grafana.authProxy.caddy.autoLoginEmail | string | `""` |  |
| grafana.authProxy.caddy.autoLoginRole | string | `"Viewer"` |  |
| grafana.authProxy.caddy.autoLoginUser | string | `"viewer"` |  |
| grafana.authProxy.caddy.enabled | bool | `false` |  |
| grafana.authProxy.caddy.image | string | `"caddy:2-alpine"` |  |
| grafana.authProxy.caddy.resources.limits.memory | string | `"64Mi"` |  |
| grafana.authProxy.caddy.resources.requests.cpu | string | `"10m"` |  |
| grafana.authProxy.caddy.resources.requests.memory | string | `"32Mi"` |  |
| grafana.authProxy.caddy.trustedIPs | list | `[]` |  |
| grafana.authProxy.caddy.trustedProxyCIDRs | list | `[]` |  |
| grafana.authProxy.enableLoginToken | bool | `false` |  |
| grafana.authProxy.enabled | bool | `false` |  |
| grafana.authProxy.headerName | string | `"X-WEBAUTH-USER"` |  |
| grafana.authProxy.headerProperty | string | `"username"` |  |
| grafana.authProxy.headersEmail | string | `""` |  |
| grafana.authProxy.headersGroups | string | `""` |  |
| grafana.authProxy.headersLogin | string | `""` |  |
| grafana.authProxy.headersName | string | `""` |  |
| grafana.authProxy.headersRole | string | `""` |  |
| grafana.authProxy.syncTtl | int | `60` |  |
| grafana.authProxy.whitelist | string | `""` |  |
| grafana.connector | string | `""` |  |
| grafana.downloadDashboardsResources.limits.memory | string | `"24Mi"` |  |
| grafana.downloadDashboardsResources.requests.cpu | string | `"10m"` |  |
| grafana.downloadDashboardsResources.requests.memory | string | `"16Mi"` |  |
| grafana.env | object | `{}` |  |
| grafana.extraInitContainers | list | `[]` |  |
| grafana.extraVolumes | list | `[]` |  |
| grafana.httpRoute.enabled | bool | `true` |  |
| grafana.httpRoute.host | string | `"gf"` |  |
| grafana.httpRoute.sharedGatewayName | string | `"platform"` |  |
| grafana.httpRoute.sharedGatewayNamespace | string | `"kube-system"` |  |
| grafana.image.tag | string | `"13.3.4"` |  |
| grafana.ingress.enabled | bool | `false` |  |
| grafana.ingress.host | string | `"gf"` |  |
| grafana.ingress.ingressClassName | string | `"nginx"` |  |
| grafana.logLevel | string | `"info"` |  |
| grafana.plugins | list | `[]` |  |
| grafana.preinstalledPlugins[0].id | string | `"grafana-lokiexplore-app"` |  |
| grafana.preinstalledPlugins[0].version | string | `"3.4.0"` |  |
| grafana.preinstalledPlugins[1].id | string | `"grafana-metricsdrilldown-app"` |  |
| grafana.preinstalledPlugins[1].version | string | `"3.4.0"` |  |
| grafana.preinstalledPlugins[2].id | string | `"grafana-exploretraces-app"` |  |
| grafana.preinstalledPlugins[2].version | string | `"3.2.1"` |  |
| grafana.preinstalledPlugins[3].id | string | `"grafana-pyroscope-app"` |  |
| grafana.preinstalledPlugins[3].version | string | `"3.2.2"` |  |
| grafana.preinstalledPlugins[4].id | string | `"grafana-advisor-app"` |  |
| grafana.preinstalledPlugins[4].version | string | `"1.1.4"` |  |
| grafana.replicas | int | `2` |  |
| grafana.resources.limits.memory | string | `"1Gi"` |  |
| grafana.resources.requests.cpu | string | `"200m"` |  |
| grafana.resources.requests.memory | string | `"256Mi"` |  |
| grafana.shadowBundledPlugins | bool | `false` |  |
| grafana.sqlExpressionsEnabled | bool | `false` |  |
| grafana.ssoAuthEnabled | bool | `false` |  |
| grafana.ssoEmailAttributePath | string | `"email"` |  |
| grafana.ssoLoginAttributePath | string | `"email"` |  |
| grafana.ssoRoleAttributePath | string | `""` |  |
| grafana.tenants | list | `[]` |  |
| grafanaChart.releaseName | string | `"gf"` |  |
| grafanaChart.version | string | `"14.7.1"` |  |
| namePrefix | string | `""` |  |
| useCustomFqdn | bool | `true` |  |

----------------------------------------------
Autogenerated from chart metadata using [helm-docs v1.15.1](https://github.com/norwoodj/helm-docs/releases/v1.15.1)
