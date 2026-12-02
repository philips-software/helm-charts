{{/*
Expand the name of the chart.
*/}}
{{- define "agentgateway-bootstrap.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "agentgateway-bootstrap.fullname" -}}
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

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "agentgateway-bootstrap.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "agentgateway-bootstrap.labels" -}}
helm.sh/chart: {{ include "agentgateway-bootstrap.chart" . }}
{{ include "agentgateway-bootstrap.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ include "agentgateway-bootstrap.managedBy" . }}
{{- include "agentgateway-bootstrap.ownerLabels" . }}
{{- end }}

{{/*
Owner label rendered from environmentConfig.owner so workloads satisfy the
require-owner-label Kyverno policy. Omitted when unset.
*/}}
{{- define "agentgateway-bootstrap.ownerLabels" -}}
{{- if .Values.environmentConfig.owner }}
owner: {{ .Values.environmentConfig.owner | quote }}
{{- end }}
{{- end }}

{{/*
Value for the app.kubernetes.io/managed-by label, overridden by
environmentConfig.managedBy when set.
*/}}
{{- define "agentgateway-bootstrap.managedBy" -}}
{{- .Values.environmentConfig.managedBy | default .Release.Service -}}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "agentgateway-bootstrap.selectorLabels" -}}
app.kubernetes.io/name: {{ include "agentgateway-bootstrap.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Substitute variables in a string
Supports variables like ${resourcePrefix}, ${region}, ${accountId}
Usage: include "agentgateway-bootstrap.substituteVars" (dict "str" .Values.myValue "ctx" .)
*/}}
{{- define "agentgateway-bootstrap.substituteVars" -}}
{{- $str := .str }}
{{- $ctx := .ctx }}
{{- if $ctx.Values.environmentConfig }}
{{- if $ctx.Values.environmentConfig.resourcePrefix }}
{{- $str = $str | replace "${resourcePrefix}" $ctx.Values.environmentConfig.resourcePrefix }}
{{- end }}
{{- if $ctx.Values.environmentConfig.region }}
{{- $str = $str | replace "${region}" $ctx.Values.environmentConfig.region }}
{{- end }}
{{- if $ctx.Values.environmentConfig.accountId }}
{{- $str = $str | replace "${accountId}" (printf "%v" $ctx.Values.environmentConfig.accountId) }}
{{- end }}
{{- end }}
{{- $str }}
{{- end }}

{{/*
Validate required configuration values
*/}}
{{/*
Name of the CNPG Cluster provisioned for LLM cost tracking.
*/}}
{{- define "agentgateway-bootstrap.postgresClusterName" -}}
{{- .Values.database.clusterName | default (printf "%s-db" .Values.gateway.name) -}}
{{- end }}

{{/*
Host the app connects to for its database. database.connectionOverride.host
points it at a different Cluster/claim's -rw service (e.g. during a CNPG
major-version upgrade cutover); empty (default) uses this chart's own
Cluster's -rw service.
*/}}
{{- define "agentgateway-bootstrap.postgresHost" -}}
{{- .Values.database.connectionOverride.host | default (printf "%s-rw" (include "agentgateway-bootstrap.postgresClusterName" .)) -}}
{{- end }}

{{/*
Name of the Secret the app reads DB_PASSWORD from. database.connectionOverride.secretName
overrides it outright (e.g. pointing at a DIFFERENT, already-migrated
claim's connection Secret during a cutover). Otherwise defaults based on
database.provisioner: CNPG's own generated <clusterName>-app Secret for
"chart" (the Cluster this chart renders directly), or the Postgres claim's
own writeConnectionSecretToRef Secret (<clusterName>-connection) for
"crossplane" - both happen to use key "password", kept independently
configurable via connectionOverride.secretKey regardless.
*/}}
{{- define "agentgateway-bootstrap.postgresPasswordSecretName" -}}
{{- if .Values.database.connectionOverride.secretName -}}
{{- .Values.database.connectionOverride.secretName -}}
{{- else if eq (.Values.database.provisioner | default "chart") "crossplane" -}}
{{- printf "%s-connection" (include "agentgateway-bootstrap.postgresClusterName" .) -}}
{{- else -}}
{{- printf "%s-app" (include "agentgateway-bootstrap.postgresClusterName" .) -}}
{{- end -}}
{{- end }}

{{- define "agentgateway-bootstrap.validateConfig" -}}
{{- if not .Values.argoProject }}
{{- fail "argoProject is required and cannot be empty" }}
{{- end }}
{{- if not (or (eq .Values.mode "kubernetes") (eq .Values.mode "standalone")) }}
{{- fail "mode must be either 'kubernetes' or 'standalone'" }}
{{- end }}
{{- if eq .Values.mode "kubernetes" }}
  {{- if not .Values.agentgatewayCrdsChart.version }}
  {{- fail "agentgatewayCrdsChart.version is required when mode is 'kubernetes'" }}
  {{- end }}
  {{- if not .Values.agentgatewayChart.version }}
  {{- fail "agentgatewayChart.version is required when mode is 'kubernetes'" }}
  {{- end }}
{{- end }}
{{- if eq .Values.mode "standalone" }}
  {{- if not .Values.agentgatewayStandaloneChart.version }}
  {{- fail "agentgatewayStandaloneChart.version is required when mode is 'standalone'" }}
  {{- end }}
{{- end }}
{{- if .Values.jwt.enabled }}
  {{- if not .Values.jwt.issuer }}
  {{- fail "jwt.issuer is required when jwt.enabled is true" }}
  {{- end }}
  {{- if not .Values.jwt.externalIssuer.host }}
  {{- fail "jwt.externalIssuer.host is required when jwt.enabled is true" }}
  {{- end }}
  {{- if not .Values.jwt.audiences }}
  {{- fail "jwt.audiences is required when jwt.enabled is true" }}
  {{- end }}
{{- end }}
{{- end }}
