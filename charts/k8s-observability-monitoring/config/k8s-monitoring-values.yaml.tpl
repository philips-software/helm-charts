cluster:
  name: {{ .Values.clusterName }}

{{- if .Values.destinations }}
destinations:
{{- range $name, $dest := .Values.destinations }}
{{- if not $dest.customAlloyOnly }}
  {{- /* Every key reaches the upstream destination except the bootstrap-only ones
         (customAlloyOnly, insecure, insecureSkipVerify) and the few this chart
         manages: type (default otlp), auth.type and the basic-auth key defaults,
         tls.insecure/insecureSkipVerify derived from the bootstrap flags, tenantId
         (always a string) and secret.create (default false). Chart-managed values
         win over the user's. Empty processors/sendingQueue/secret are left out. */}}
  {{- $out := omit $dest "customAlloyOnly" "insecure" "insecureSkipVerify" "type" "auth" "tenantId" "tls" "secret" "processors" "sendingQueue" }}
  {{- $_ := set $out "type" ($dest.type | default "otlp") }}
  {{- if $dest.auth }}
  {{- /* auth.audience is bootstrap-only: no version of this chart ever read it and the
         upstream auth block has no such key, but live consumers set it next to
         `type: spiffe` (the SPIFFE audience is spiffe.audience). Forwarding it would
         change their render. */}}
  {{- $auth := omit (deepCopy $dest.auth) "audience" }}
  {{- $_ := set $auth "type" ($dest.auth.type | default "none") }}
  {{- if eq $auth.type "basic" }}
  {{- $_ := set $auth "usernameKey" ($dest.auth.usernameKey | default "username" | toString) }}
  {{- $_ := set $auth "passwordKey" ($dest.auth.passwordKey | default "apiKey" | toString) }}
  {{- end }}
  {{- $_ := set $out "auth" $auth }}
  {{- end }}
  {{- if $dest.tenantId }}
  {{- $_ := set $out "tenantId" ($dest.tenantId | toString) }}
  {{- end }}
  {{- $tls := deepCopy ($dest.tls | default dict) }}
  {{- if $dest.insecure }}
  {{- $_ := set $tls "insecure" true }}
  {{- end }}
  {{- if $dest.insecureSkipVerify }}
  {{- $_ := set $tls "insecureSkipVerify" true }}
  {{- end }}
  {{- if $tls }}
  {{- $_ := set $out "tls" $tls }}
  {{- end }}
  {{- if $dest.secret }}
  {{- $secret := deepCopy $dest.secret }}
  {{- $_ := set $secret "create" ($dest.secret.create | default false) }}
  {{- $_ := set $out "secret" $secret }}
  {{- end }}
  {{- if $dest.processors }}
  {{- $_ := set $out "processors" $dest.processors }}
  {{- end }}
  {{- if $dest.sendingQueue }}
  {{- $_ := set $out "sendingQueue" $dest.sendingQueue }}
  {{- end }}
  {{ $name }}:
    {{- toYaml $out | nindent 4 }}
{{- end }}
{{- end }}
{{- else }}
destinations: {}
{{- end }}

# Collectors
collectors:
  {{- $needsMetricsCollector := or (and .Values.prometheusOperatorObjects.enabled (not (and .Values.customAlloy .Values.customAlloy.enabled .Values.customAlloy.replaceUpstreamCollector))) .Values.clusterMetrics.enabled }}
  {{- if $needsMetricsCollector }}
  alloy-metrics:
    presets: [clustered, statefulset, medium]
    {{- include "k8s-monitoring.collectorAlloyBlock" (dict "ctx" . "name" "alloy-metrics") | nindent 4 }}
  {{- end }}
  {{- /* Declared only when something uses it, mirroring upstream's own rule (used by a
         feature, has extraConfig, or remoteConfig.enabled): upstream refuses to render a
         declared collector nothing uses, so turning pod logs off must not break the render.
         Hubble flows count, they ride on alloy-logs' extraConfig. Upstream merges
         collectorCommon.alloy into every collector before checking, so extraConfig or
         remoteConfig set there counts too. */}}
  {{- $alloyLogsOverride := index .Values.collectors "alloy-logs" | default dict }}
  {{- $alloyCommon := dig "alloy" dict (.Values.collectorCommon | default dict) }}
  {{- $needsLogsCollector := or .Values.podLogsViaLoki.enabled .Values.hubbleFlowLogs.enabled (dig "extraConfig" "" $alloyLogsOverride) (dig "remoteConfig" "enabled" false $alloyLogsOverride) (dig "extraConfig" "" $alloyCommon) (dig "remoteConfig" "enabled" false $alloyCommon) }}
  {{- if $needsLogsCollector }}
  alloy-logs:
    presets: [small, filesystem-log-reader, daemonset]
    {{- include "k8s-monitoring.collectorAlloyBlock" (dict "ctx" . "name" "alloy-logs") | nindent 4 }}
  {{- end }}
  {{- if .Values.applicationObservability.enabled }}
  alloy-receiver:
    presets: [small, deployment]
    {{- include "k8s-monitoring.collectorAlloyBlock" (dict "ctx" . "name" "alloy-receiver") | nindent 4 }}
  {{- end }}

# Alloy Operator
alloy-operator:
  deploy: true
  {{- if .Values.alloyOperator.crds }}
  crds:
    {{- toYaml .Values.alloyOperator.crds | nindent 4 }}
  {{- end }}
  waitForAlloyRemoval:
    enabled: true
    nodeSelector:
      kubernetes.io/os: linux

# Prometheus Operator Objects
# enabled/collector, serviceMonitors.labelExpressions (user list + KSM exclusion) and
# serviceMonitors.allowArbitraryFileAccess are chart-managed; every other key is passed
# through to the upstream feature.
prometheusOperatorObjects:
  {{- if and .Values.customAlloy .Values.customAlloy.enabled .Values.customAlloy.replaceUpstreamCollector }}
  enabled: false
  {{- else }}
  enabled: {{ .Values.prometheusOperatorObjects.enabled }}
  collector: alloy-metrics
  {{- end }}
  {{- if .Values.prometheusOperatorObjects.destinations }}
  destinations: {{ toYaml .Values.prometheusOperatorObjects.destinations | nindent 4 }}
  {{- end }}
  {{- if .Values.prometheusOperatorObjects.serviceMonitors }}
  serviceMonitors:
    {{- $labelExpressions := list }}
    {{- if .Values.prometheusOperatorObjects.serviceMonitors.labelExpressions }}
    {{- $labelExpressions = .Values.prometheusOperatorObjects.serviceMonitors.labelExpressions }}
    {{- end }}
    {{- /* Whoever scrapes KSM directly (customAlloy, or upstream clusterMetrics), its
           ServiceMonitor (e.g. kube-prometheus-stack's) must not be scraped as well: that
           duplicates every series, and without the clusterMetrics relabel fix below the
           webhook service_* labels corrupt the job label of the whole scrape. */}}
    {{- $upstreamKSM := and .Values.clusterMetrics.enabled (ne (dig "kube-state-metrics" "enabled" true .Values.clusterMetrics) false) }}
    {{- if or (and .Values.customAlloy .Values.customAlloy.enabled) $upstreamKSM }}
    {{- $ksmExclusion := dict "key" "app.kubernetes.io/name" "operator" "NotIn" "values" (list "kube-state-metrics") }}
    {{- $labelExpressions = append $labelExpressions $ksmExclusion }}
    {{- end }}
    {{- if gt (len $labelExpressions) 0 }}
    labelExpressions:
      {{- toYaml $labelExpressions | nindent 6 }}
    {{- end }}
    {{- /* Forward to the upstream feature-prometheus-operator-objects, which supports
           serviceMonitors.allowArbitraryFileAccess (default false). Without this the
           top-level prometheusOperatorObjects.allowArbitraryFileAccess only reached the
           customAlloy configmap, so once customAlloy is disabled Alloy drops any
           ServiceMonitor that uses bearerTokenFile (KPS's kube-apiserver, kube-etcd,
           kube-scheduler, kube-controller-manager, coredns, kube-proxy, kubelet) with
           "disallowed because allow_arbitrary_file_access is false". */}}
    {{- if or .Values.prometheusOperatorObjects.allowArbitraryFileAccess .Values.prometheusOperatorObjects.serviceMonitors.allowArbitraryFileAccess }}
    allowArbitraryFileAccess: true
    {{- end }}
    {{- if .Values.prometheusOperatorObjects.serviceMonitors.extraDiscoveryRules }}
    extraDiscoveryRules: |
{{ .Values.prometheusOperatorObjects.serviceMonitors.extraDiscoveryRules | indent 6 }}
    {{- end }}
    {{- if .Values.prometheusOperatorObjects.serviceMonitors.extraMetricProcessingRules }}
    extraMetricProcessingRules: |
{{ .Values.prometheusOperatorObjects.serviceMonitors.extraMetricProcessingRules | indent 6 }}
    {{- end }}
    {{- if .Values.prometheusOperatorObjects.serviceMonitors.metricsTuning }}
    metricsTuning:
      {{- toYaml .Values.prometheusOperatorObjects.serviceMonitors.metricsTuning | nindent 6 }}
    {{- end }}
    {{- with omit .Values.prometheusOperatorObjects.serviceMonitors "labelExpressions" "allowArbitraryFileAccess" "extraDiscoveryRules" "extraMetricProcessingRules" "metricsTuning" }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- end }}
  {{- /* Top-level allowArbitraryFileAccess is bootstrap-only: it feeds
         serviceMonitors.allowArbitraryFileAccess above and the custom-alloy ConfigMap. */}}
  {{- with omit .Values.prometheusOperatorObjects "enabled" "collector" "destinations" "allowArbitraryFileAccess" "serviceMonitors" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}

# Cluster Metrics
clusterMetrics:
  enabled: {{ .Values.clusterMetrics.enabled }}
  collector: alloy-metrics
  {{- if .Values.clusterMetrics.destinations }}
  destinations: {{ toYaml .Values.clusterMetrics.destinations | nindent 4 }}
  {{- end }}
  {{- /* kubelet/kubeletResource: enabled stays computed (customAlloy scrapes the
         kubelet itself when customAlloy.kubelet.enabled); every other key is forwarded. */}}
  {{- $customKubelet := and .Values.customAlloy .Values.customAlloy.enabled .Values.customAlloy.kubelet.enabled }}
  {{- range $sub := list "kubelet" "kubeletResource" }}
  {{- $cfg := index $.Values.clusterMetrics $sub }}
  {{- if $cfg }}
  {{ $sub }}:
    {{- if $customKubelet }}
    enabled: false
    {{- else }}
    enabled: {{ $cfg.enabled }}
    {{- end }}
    {{- with omit $cfg "enabled" }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- end }}
  {{- end }}
  {{- if .Values.clusterMetrics.enabled }}
  {{- with omit .Values.clusterMetrics "enabled" "collector" "destinations" "kubelet" "kubeletResource" "kube-state-metrics" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}
  {{- $ksm := index .Values.clusterMetrics "kube-state-metrics" | default dict }}
  kube-state-metrics:
    {{- with omit $ksm "extraMetricProcessingRules" }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
    # KSM's webhook clientconfig metrics carry the webhook's service_name/service_namespace.
    # The OTLP destination copies those onto the scrape's (shared) resource, so every KSM
    # series would get that service's identity as its job label. Rename them first.
    extraMetricProcessingRules: |
      rule {
        regex       = "service_(name|namespace)"
        replacement = "webhook_service_$1"
        action      = "labelmap"
      }
      rule {
        regex  = "service_(name|namespace)"
        action = "labeldrop"
      }
      {{- with $ksm.extraMetricProcessingRules }}
      {{- . | nindent 6 }}
      {{- end }}
  {{- end }}

# Pod Logs via Loki
# enabled/collector/extraLogProcessingStages are chart-managed; dropKubeProbe and
# excludeNamespaces are bootstrap-only (they become chart stages). Every other key
# is passed through to the upstream podLogsViaLoki feature.
podLogsViaLoki:
  enabled: {{ .Values.podLogsViaLoki.enabled }}
  collector: alloy-logs
  {{- with .Values.podLogsViaLoki.destinations }}
  destinations: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- $hasDropKubeProbe := .Values.podLogsViaLoki.dropKubeProbe }}
  {{- $hasExcludeNamespaces := and .Values.podLogsViaLoki.excludeNamespaces (gt (len .Values.podLogsViaLoki.excludeNamespaces) 0) }}
  {{- $userStages := .Values.podLogsViaLoki.extraLogProcessingStages }}
  {{- if or $hasDropKubeProbe $hasExcludeNamespaces $userStages }}
  # The chart's own stages run first, then the user's extraLogProcessingStages.
  extraLogProcessingStages: |
    {{- if $hasDropKubeProbe }}
    stage.drop {
      source = ""
      expression = "kube-probe/"
      drop_counter_reason = "kube-probe"
    }
    {{- end }}
    {{- if $hasExcludeNamespaces }}
    {{- range .Values.podLogsViaLoki.excludeNamespaces }}
    stage.match {
      selector = "{namespace=\"{{ . }}\"}"
      action = "drop"
      drop_counter_reason = "excluded-namespace"
    }
    {{- end }}
    {{- end }}
    {{- with $userStages }}
    {{- . | nindent 4 }}
    {{- end }}
  {{- end }}
  {{- with omit .Values.podLogsViaLoki "enabled" "collector" "destinations" "dropKubeProbe" "excludeNamespaces" "extraLogProcessingStages" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}

# Application Observability
# enabled/collector are chart-managed; every other key (receivers, processors,
# metrics, logs, traces, ...) is passed through to the upstream feature.
applicationObservability:
  enabled: {{ .Values.applicationObservability.enabled }}
  {{- if .Values.applicationObservability.enabled }}
  collector: alloy-receiver
  {{- end }}
  {{- with .Values.applicationObservability.destinations }}
  destinations: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.applicationObservability.processors }}
  processors:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with omit .Values.applicationObservability "enabled" "collector" "destinations" "processors" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}

# Auto-instrumentation
# enabled is chart-managed; every other key is passed through to the upstream feature.
autoInstrumentation:
  enabled: {{ .Values.autoInstrumentation.enabled }}
  {{- with .Values.autoInstrumentation.destinations }}
  destinations: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with omit .Values.autoInstrumentation "enabled" "destinations" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}

# Telemetry Services
# kube-state-metrics.deploy / node-exporter.deploy (default false) and node-exporter's
# priorityClassName/tolerations (when the bootstrap flags set them) are chart-managed;
# every other key, and every other telemetry service, is passed through.
{{- $ksmSvc := index .Values.telemetryServices "kube-state-metrics" | default dict }}
{{- $neSvc := index .Values.telemetryServices "node-exporter" | default dict }}
{{- $nePriority := and $neSvc.deploy .Values.daemonSetPriorityClassName }}
{{- $neTolerations := and $neSvc.deploy .Values.dedicatedNodeToleration.enabled }}
{{- $neRest := omit $neSvc "deploy" }}
{{- if $nePriority }}{{ $neRest = omit $neRest "priorityClassName" }}{{ end }}
{{- if $neTolerations }}{{ $neRest = omit $neRest "tolerations" }}{{ end }}
telemetryServices:
  kube-state-metrics:
    deploy: {{ $ksmSvc.deploy | default false }}
    {{- with omit $ksmSvc "deploy" }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  node-exporter:
    deploy: {{ $neSvc.deploy | default false }}
    {{- if $nePriority }}
    priorityClassName: {{ .Values.daemonSetPriorityClassName | quote }}
    {{- end }}
    {{- if $neTolerations }}
    # Replaces prometheus-node-exporter's default list, so keep its tolerate-all-NoSchedule entry.
    tolerations:
      - effect: NoSchedule
        operator: Exists
      - key: {{ .Values.dedicatedNodeToleration.key | quote }}
        operator: {{ .Values.dedicatedNodeToleration.operator | quote }}
        {{- if .Values.dedicatedNodeToleration.value }}
        value: {{ .Values.dedicatedNodeToleration.value | quote }}
        {{- end }}
        effect: {{ .Values.dedicatedNodeToleration.effect | quote }}
    {{- end }}
    {{- with $neRest }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- with omit .Values.telemetryServices "kube-state-metrics" "node-exporter" }}
  {{- toYaml . | nindent 2 }}
  {{- end }}

# Collector Common
{{- if .Values.collectorCommon }}
collectorCommon:
  {{- toYaml .Values.collectorCommon | nindent 2 }}
{{- end }}
