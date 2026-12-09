{{/*
Validate clusterName is set to a non-empty value.
Usage: {{ include "k8s-monitoring.validateClusterName" . }}
*/}}
{{- define "k8s-monitoring.validateClusterName" -}}
  {{- if not (or .Values.clusterName (ne .Values.clusterName "")) -}}
    {{- fail "clusterName must be set to a non-empty value at install time (e.g., --set clusterName=my-cluster)" -}}
  {{- end }}
{{- end }}

{{/*
Produce the Alloy values fragment that attaches the spiffe-helper sidecar to an upstream
collector, so it can authenticate to SPIFFE (bearerToken) destinations. Mirrors the sidecar
wiring used by custom-alloy. Reuses the <release>-custom-alloy-spiffe-helper ConfigMap.
Usage: {{ include "k8s-monitoring.spiffeCollectorValues" . }}  (pass the root context)
*/}}
{{- define "k8s-monitoring.spiffeCollectorValues" -}}
controller:
  initContainers:
    - name: spiffe-helper-init
      image: {{ .Values.spiffe.helper.image }}
      args: ["-config", "/etc/spiffe-helper/spiffe-helper.conf", "-daemon-mode=false"]
      resources:
        {{- toYaml .Values.spiffe.helper.resources | nindent 8 }}
      volumeMounts:
        - { name: spiffe-workload-api, mountPath: /spiffe-workload-api, readOnly: true }
        - { name: spiffe-helper-config, mountPath: /etc/spiffe-helper, readOnly: true }
        - { name: spiffe-jwt, mountPath: {{ dir .Values.spiffe.jwtPath | quote }} }
  extraContainers:
    - name: spiffe-helper
      image: {{ .Values.spiffe.helper.image }}
      args: ["-config", "/etc/spiffe-helper/spiffe-helper.conf"]
      resources:
        {{- toYaml .Values.spiffe.helper.resources | nindent 8 }}
      volumeMounts:
        - { name: spiffe-workload-api, mountPath: /spiffe-workload-api, readOnly: true }
        - { name: spiffe-helper-config, mountPath: /etc/spiffe-helper, readOnly: true }
        - { name: spiffe-jwt, mountPath: {{ dir .Values.spiffe.jwtPath | quote }} }
  volumes:
    extra:
      - { name: spiffe-workload-api, csi: { driver: csi.spiffe.io, readOnly: true } }
      - name: spiffe-helper-config
        configMap:
          name: {{ .Release.Name }}-custom-alloy-spiffe-helper
      - { name: spiffe-jwt, emptyDir: {} }
alloy:
  mounts:
    extra:
      - { name: spiffe-jwt, mountPath: {{ dir .Values.spiffe.jwtPath | quote }}, readOnly: true }
{{- end }}

{{/*
Concatenate the list-valued "extra"/"tolerations" keys (controller.volumes.extra,
alloy.mounts.extra and controller.tolerations) across a list of Alloy-values fragments,
returning a single merged dict. mergeOverwrite REPLACES lists, so we must concat these
explicitly -- otherwise a later fragment's tolerations (e.g. the dedicated-node toleration)
would silently drop an earlier fragment's own controller.tolerations (e.g. a per-collector
override), rather than adding to them. Input: a list of dicts. Output: merged dict.
Usage: {{ include "k8s-monitoring.mergeAlloyFragments" (list $frag1 $frag2) | fromYaml ... }}
*/}}
{{- define "k8s-monitoring.mergeAlloyFragments" -}}
{{- $merged := dict -}}
{{- $vols := list -}}
{{- $mounts := list -}}
{{- $tolerations := list -}}
{{- range . -}}
  {{- $f := deepCopy . -}}
  {{- $vols = concat $vols (dig "controller" "volumes" "extra" (list) $f) -}}
  {{- $mounts = concat $mounts (dig "alloy" "mounts" "extra" (list) $f) -}}
  {{- $tolerations = concat $tolerations (dig "controller" "tolerations" (list) $f) -}}
  {{- $merged = mergeOverwrite $merged $f -}}
{{- end -}}
{{- if gt (len $vols) 0 -}}
  {{- $_ := set $merged "controller" (mergeOverwrite (dig "controller" (dict) $merged) (dict "volumes" (dict "extra" $vols))) -}}
{{- end -}}
{{- if gt (len $mounts) 0 -}}
  {{- $_ := set $merged "alloy" (mergeOverwrite (dig "alloy" (dict) $merged) (dict "mounts" (dict "extra" $mounts))) -}}
{{- end -}}
{{- if gt (len $tolerations) 0 -}}
  {{- $_ := set $merged "controller" (mergeOverwrite (dig "controller" (dict) $merged) (dict "tolerations" $tolerations)) -}}
{{- end -}}
{{- toYaml $merged -}}
{{- end }}

{{/*
Alloy values fragment adding the configured dedicated-node toleration to an upstream
collector's controller, so e.g. alloy-logs still schedules onto nodes tainted for dedicated
workloads (such as the kafka-dedicated nodes tainted by mimir-bootstrap/tempo-bootstrap's
kafkaNodePool).
Upstream's daemonset preset already tolerates every NoSchedule taint, but any
controller.tolerations list replaces the preset's (lists are not merged), so the fragment
repeats that toleration first -- without it alloy-logs drops off every node with another
NoSchedule taint (e.g. k3s CriticalAddonsOnly).
Usage: {{ include "k8s-monitoring.dedicatedNodeTolerationValues" . }}
*/}}
{{- define "k8s-monitoring.dedicatedNodeTolerationValues" -}}
controller:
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

{{/*
Compute the merged Alloy values for a named upstream collector by collecting fragments
(daemonSetPriorityClassName on alloy-logs + per-collector overrides + spiffe-helper when
listed in spiffe.collectors + Hubble and the dedicated-node toleration on alloy-logs), then concatenating their list-valued extras. Emits
the merged collector values (top-level controller/alloy/etc. keys) for use under the collector
name, or nothing if no fragments apply.
Usage: {{ include "k8s-monitoring.collectorAlloyBlock" (dict "ctx" . "name" "alloy-logs") }}
*/}}
{{- define "k8s-monitoring.collectorAlloyBlock" -}}
{{- $ctx := .ctx -}}
{{- $name := .name -}}
{{- $frags := list -}}
{{- /* No CPU limits, ever (CFS throttling adds real pipeline latency even when average
       usage looks fine). Prepended first, as a plain template-constructed dict rather than
       a values.yaml default, because setting cpu: null only in this chart's own bundled
       values.yaml does not reliably survive: a leaf whose containing map has no other
       non-null sibling gets silently dropped somewhere in deepCopy/mergeOverwrite below
       when sourced purely from chart defaults (confirmed empirically - a values-sourced
       override with the same shape does survive, a chart-default-only one does not). A
       per-collector override below can still set a real memory limit on top; this only
       ever suppresses cpu. */ -}}
{{- $frags = append $frags (dict "alloy" (dict "resources" (dict "limits" (dict "cpu" nil)))) -}}
{{- /* First, so a per-collector controller.priorityClassName override (merged after) wins. */ -}}
{{- if and (eq $name "alloy-logs") $ctx.Values.daemonSetPriorityClassName -}}
  {{- $frags = append $frags (dict "controller" (dict "priorityClassName" $ctx.Values.daemonSetPriorityClassName)) -}}
{{- end -}}
{{- $override := index $ctx.Values.collectors $name -}}
{{- if $override -}}
  {{- $frags = append $frags (deepCopy $override) -}}
{{- end -}}
{{- if and $ctx.Values.spiffe.enabled (has $name $ctx.Values.spiffe.collectors) -}}
  {{- $frags = append $frags (include "k8s-monitoring.spiffeCollectorValues" $ctx | fromYaml) -}}
{{- end -}}
{{- if and (eq $name "alloy-logs") $ctx.Values.hubbleFlowLogs.enabled -}}
  {{- $frags = append $frags (include "k8s-monitoring.hubbleMountValues" $ctx | fromYaml) -}}
{{- end -}}
{{- if and (eq $name "alloy-logs") $ctx.Values.dedicatedNodeToleration.enabled -}}
  {{- $frags = append $frags (include "k8s-monitoring.dedicatedNodeTolerationValues" $ctx | fromYaml) -}}
{{- end -}}
{{- if gt (len $frags) 0 -}}
  {{- $merged := include "k8s-monitoring.mergeAlloyFragments" $frags | fromYaml -}}
{{ toYaml $merged }}
{{- end -}}
{{- end }}

{{/*
Resolve the list of destination NAMES that Hubble flows should be shipped to.
hubbleFlowLogs.destinations if non-empty, else podLogsViaLoki.destinations if non-empty,
else all destinations whose logs.enabled is true.
Usage: {{ include "k8s-monitoring.hubbleDestinations" . }}  -> space-separated names
*/}}
{{- define "k8s-monitoring.hubbleDestinations" -}}
{{- $names := list -}}
{{- if gt (len .Values.hubbleFlowLogs.destinations) 0 -}}
  {{- $names = .Values.hubbleFlowLogs.destinations -}}
{{- else if gt (len .Values.podLogsViaLoki.destinations) 0 -}}
  {{- $names = .Values.podLogsViaLoki.destinations -}}
{{- else -}}
  {{- range $name, $dest := .Values.destinations -}}
    {{- if and (hasKey $dest "logs") $dest.logs.enabled -}}
      {{- $names = append $names $name -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $names | join " " -}}
{{- end }}

{{/*
Render the Alloy extraConfig sub-pipeline that tails the Hubble export file and ships flows to
each resolved destination's OTLP exporter, with its own small batch. Returns a raw Alloy
config string (placed at collectors.alloy-logs.extraConfig — a top-level collector key).
Usage: {{ include "k8s-monitoring.hubbleExtraConfig" . }}
*/}}
{{- define "k8s-monitoring.hubbleExtraConfig" -}}
{{- $ctx := . -}}
{{- $destNames := splitList " " (include "k8s-monitoring.hubbleDestinations" .) -}}
{{- $exporters := list -}}
{{- range $destNames -}}
  {{- if . -}}
    {{- $san := . | lower | replace " " "_" | replace "-" "_" -}}
    {{- $dest := index $ctx.Values.destinations . -}}
    {{- if and $dest (eq (dig "protocol" "http" $dest) "grpc") -}}
      {{- $exporters = append $exporters (printf "otelcol.exporter.otlp.%s.input" $san) -}}
    {{- else -}}
      {{- $exporters = append $exporters (printf "otelcol.exporter.otlphttp.%s.input" $san) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
local.file_match "hubble" {
  path_targets = [{
    __path__ = {{ .Values.hubbleFlowLogs.exportFilePath | quote }},
    job      = "cilium/hubble-flows",
  }]
}
loki.source.file "hubble" {
  targets    = local.file_match.hubble.targets
  forward_to = [loki.process.hubble.receiver]
  // Positions live in alloy-logs' storage path, which does not survive a pod replacement.
  // Without this every new pod re-reads the whole export file (Cilium rotates it at
  // hubble-export-file-max-size-mb, 50MB by default): a burst that times out the gateway
  // and re-ships flows already delivered. Costs the flows written during the replacement.
  tail_from_end = true
}
loki.process "hubble" {
  stage.json {
    expressions = {
      verdict   = "flow.verdict",
      flow_type = "flow.Type",
      src_ns    = "flow.source.namespace",
      dst_ns    = "flow.destination.namespace",
    }
  }
  stage.structured_metadata {
    values = { verdict = "", flow_type = "", src_ns = "", dst_ns = "" }
  }
  forward_to = [otelcol.receiver.loki.hubble.receiver]
}
otelcol.receiver.loki "hubble" {
  output { logs = [otelcol.processor.transform.hubble.input] }
}
otelcol.processor.transform "hubble" {
  error_mode = "ignore"
  log_statements {
    context = "resource"
    statements = [
      `set(attributes["service.name"], "hubble-flows")`,
      `set(attributes["service.namespace"], "cilium")`,
      `set(attributes["k8s.cluster.name"], {{ .Values.clusterName | quote }})`,
    ]
  }
  output { logs = [otelcol.processor.batch.hubble.input] }
}
otelcol.processor.batch "hubble" {
  timeout             = "2s"
  send_batch_size     = {{ .Values.hubbleFlowLogs.batchMaxSize }}
  send_batch_max_size = {{ .Values.hubbleFlowLogs.batchMaxSize }}
  output {
    logs = [{{ $exporters | join ", " }}]
  }
}
{{- end }}

{{/*
Alloy values fragment giving alloy-logs a read-only hostPath mount of the Hubble export dir.
Usage: {{ include "k8s-monitoring.hubbleMountValues" . }}
*/}}
{{- define "k8s-monitoring.hubbleMountValues" -}}
{{- $dir := dir .Values.hubbleFlowLogs.exportFilePath -}}
{{- /* extraConfig is a TOP-LEVEL collector key in the upstream k8s-monitoring schema
       (collectors.<name>.extraConfig), a sibling of `alloy:` — NOT alloy.extraConfig.
       The upstream chart reads it from the collector dict via collectors.extraConfig.alloy,
       so nesting it under `alloy:` makes the operator silently ignore it (the generated
       Alloy config never contains the Hubble pipeline). Keep it at the collector top level. */ -}}
extraConfig: |-
{{ include "k8s-monitoring.hubbleExtraConfig" . | indent 2 }}
{{- /* DirectoryOrCreate, not Directory: Cilium only creates the export dir once it has flows to
       write, so on a fresh node (new Karpenter worker, replaced master) the mount would fail and
       hold back the whole alloy-logs pod -- pod logs included -- until then. */}}
controller:
  volumes:
    extra:
      - name: hubble-export
        hostPath:
          path: {{ $dir | quote }}
          type: DirectoryOrCreate
alloy:
  mounts:
    extra:
      - name: hubble-export
        mountPath: {{ $dir | quote }}
        readOnly: true
{{- end }}

{{/*
Validate Hubble flow-log configuration.
Usage: {{ include "k8s-monitoring.validateHubbleFlowLogs" . }}
*/}}
{{- define "k8s-monitoring.validateHubbleFlowLogs" -}}
{{- if .Values.hubbleFlowLogs.enabled -}}
  {{- $destNames := splitList " " (include "k8s-monitoring.hubbleDestinations" .) -}}
  {{- if or (eq (len $destNames) 0) (eq (join "" $destNames) "") -}}
    {{- fail "hubbleFlowLogs.enabled is true but no logs-enabled destination could be resolved. Set hubbleFlowLogs.destinations, or podLogsViaLoki.destinations, or enable logs on a destination." -}}
  {{- end -}}
  {{- range $destNames -}}
    {{- $dest := index $.Values.destinations . -}}
    {{- if and $dest $dest.auth (eq (dig "auth" "type" "" $dest) "bearerToken") -}}
      {{- if not (and $.Values.spiffe.enabled (has "alloy-logs" $.Values.spiffe.collectors)) -}}
        {{- fail (printf "hubbleFlowLogs targets destination %q which uses SPIFFE bearerToken auth, but alloy-logs has no spiffe-helper sidecar. Add \"alloy-logs\" to spiffe.collectors (and set spiffe.enabled=true), otherwise the alloy-logs DaemonSet will crash-loop with a missing token file." .) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate customAlloy.memoryLimiter. Alloy rejects out-of-range percentages at load time
(crash-looping customAlloy), and percentage mode silently sizes against node memory when
the container has no memory limit -- catch both at render time instead.
Usage: {{ include "k8s-monitoring.validateCustomAlloyMemoryLimiter" . }}
*/}}
{{- define "k8s-monitoring.validateCustomAlloyMemoryLimiter" -}}
{{- $ml := .Values.customAlloy.memoryLimiter -}}
{{- if and .Values.customAlloy.enabled $ml.enabled (not $ml.limit) -}}
  {{- $limit := $ml.limitPercentage | int -}}
  {{- $spike := $ml.spikeLimitPercentage | int -}}
  {{- if or (lt $limit 1) (gt $limit 100) -}}
    {{- fail (printf "customAlloy.memoryLimiter.limitPercentage must be between 1 and 100, got %d. Or set customAlloy.memoryLimiter.limit for a fixed limit." $limit) -}}
  {{- end -}}
  {{- if or (lt $spike 0) (ge $spike $limit) -}}
    {{- fail (printf "customAlloy.memoryLimiter.spikeLimitPercentage (%d) must be at least 0 and below limitPercentage (%d)." $spike $limit) -}}
  {{- end -}}
  {{- if not (dig "limits" "memory" "" .Values.customAlloy.resources) -}}
    {{- fail "customAlloy.memoryLimiter percentage mode needs customAlloy.resources.limits.memory: without a container memory limit the percentage is taken of node memory and the limiter never kicks in. Set the memory limit, or use customAlloy.memoryLimiter.limit." -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Fail when a feature's destinations list names a customAlloyOnly destination. Those are
rendered only into the custom-alloy ConfigMap and never passed to the upstream chart, so
upstream would only report a confusing "destination not found" (and hubbleFlowLogs'
extraConfig would reference an exporter that doesn't exist).
Usage: {{ include "k8s-monitoring.validateNoCustomAlloyOnlyRefs" . }}
*/}}
{{- define "k8s-monitoring.validateNoCustomAlloyOnlyRefs" -}}
{{- $destinations := .Values.destinations | default dict -}}
{{- range $feature := list "podLogsViaLoki" "applicationObservability" "autoInstrumentation" "prometheusOperatorObjects" "clusterMetrics" "hubbleFlowLogs" -}}
  {{- $cfg := index $.Values $feature | default dict -}}
  {{- range $name := $cfg.destinations | default list -}}
    {{- $dest := index $destinations (toString $name) -}}
    {{- if and $dest $dest.customAlloyOnly -}}
      {{- fail (printf "%s.destinations names %q, which is a customAlloyOnly destination and is not passed to the upstream chart. Remove it from %s.destinations or drop customAlloyOnly from destinations.%s." $feature (toString $name) $feature (toString $name)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
"true" when an upstream kubelet-family scrape (kubelet, kubeletResource, kubeletProbes, cadvisor)
reaches the kubelet through the API server proxy (nodeAddressFormat: proxy). That path needs
`get nodes/proxy`, which upstream's Alloy RBAC does not grant -- the scrapes fail with 403.
Usage: {{ include "k8s-monitoring.needsNodeProxyRBAC" . }}
*/}}
{{- define "k8s-monitoring.needsNodeProxyRBAC" -}}
{{- $cm := .Values.clusterMetrics -}}
{{- $need := false -}}
{{- if $cm.enabled -}}
  {{- range $k := list "kubelet" "kubeletResource" "kubeletProbes" "cadvisor" -}}
    {{- $c := index $cm $k | default dict -}}
    {{- if and (ne (toString (dig "enabled" true $c)) "false") (eq (toString (dig "nodeAddressFormat" "direct" $c)) "proxy") -}}
      {{- $need = true -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if $need }}true{{ end -}}
{{- end }}
