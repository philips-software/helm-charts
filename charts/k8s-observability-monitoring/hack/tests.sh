#!/usr/bin/env bash
# Assertions on the bootstrap chart's rendered k8s-monitoring valuesObject, plus
# real upstream renders (hack/render-nested.sh). Run: bash hack/tests.sh
set -uo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CHART_DIR"
# shellcheck source=lib.sh
source "$CHART_DIR/hack/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); echo "PASS $1"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL $1"; [[ -n "${2:-}" ]] && printf '     %s\n' "$2"; return 0; }

# check <name> <expected-json> <yq-expr> [helm-args...]
# Renders this chart and compares `yq -o=json -I=0 <expr>` on the valuesObject.
check() {
  local name="$1" expected="$2" expr="$3"
  shift 3
  if ! render_bootstrap "$CHART_DIR" "$tmp/render.yaml" "$@" 2> "$tmp/render.err"; then
    fail "$name" "render failed: $(tail -n 3 "$tmp/render.err" | tr '\n' ' ')"
    return
  fi
  values_object "$tmp/render.yaml" "$tmp/values-object.yaml"
  local got
  got="$(yq -o=json -I=0 "$expr" "$tmp/values-object.yaml" 2>&1)"
  if [[ "$got" == "$expected" ]]; then pass "$name"; else fail "$name" "expected $expected, got $got"; fi
}

# check_fail <name> <substring> [helm-args...]
# This chart's own render must fail with an error containing <substring>.
check_fail() {
  local name="$1" substring="$2"
  shift 2
  if render_bootstrap "$CHART_DIR" "$tmp/render.yaml" "$@" 2> "$tmp/render.err"; then
    fail "$name" "rendered successfully, expected an error containing: $substring"
  elif grep -qF -- "$substring" "$tmp/render.err"; then
    pass "$name"
  else
    fail "$name" "error did not contain '$substring': $(tail -n 3 "$tmp/render.err" | tr '\n' ' ')"
  fi
}

# nested_ok <name> [helm-args...]   -- the upstream chart must render too
nested_ok() {
  local name="$1"
  shift
  if "$CHART_DIR/hack/render-nested.sh" "$@" > "$tmp/nested.out" 2> "$tmp/nested.err"; then
    pass "$name"
  else
    fail "$name" "$(tail -n 5 "$tmp/nested.err" | tr '\n' ' ')"
  fi
}

# nested_fail <name> <substring> [helm-args...]   -- the upstream chart must reject it
nested_fail() {
  local name="$1" substring="$2"
  shift 2
  if "$CHART_DIR/hack/render-nested.sh" "$@" > "$tmp/nested.out" 2> "$tmp/nested.err"; then
    fail "$name" "rendered successfully, expected upstream to reject it with: $substring"
  elif grep -qF -- "$substring" "$tmp/nested.err"; then
    pass "$name"
  else
    fail "$name" "error did not contain '$substring': $(tail -n 5 "$tmp/nested.err" | tr '\n' ' ')"
  fi
}

# compat_self_test: compat-check.sh finds no diff against an identical chart, and
# does find one against a copy whose alloy-logs presets were changed.
compat_self_test() {
  if "$CHART_DIR/hack/compat-check.sh" "$CHART_DIR" > "$tmp/compat.out" 2>&1; then
    pass "harness: compat-check finds no diff against an identical chart"
  else
    fail "harness: compat-check finds no diff against an identical chart" "$(grep -v '^OK' "$tmp/compat.out" | head -n 5 | tr '\n' ' ')"
  fi
  mkdir -p "$tmp/mutated"
  cp -R "$CHART_DIR/." "$tmp/mutated/chart"
  local tpl="$tmp/mutated/chart/config/k8s-monitoring-values.yaml.tpl"
  sed 's/presets: \[small, filesystem-log-reader, daemonset\]/presets: [medium, filesystem-log-reader, daemonset]/' "$tpl" > "$tpl.new"
  if cmp -s "$tpl" "$tpl.new"; then
    fail "harness: compat-check detects a changed template" "mutation did not apply"
    return
  fi
  mv "$tpl.new" "$tpl"
  if "$CHART_DIR/hack/compat-check.sh" "$tmp/mutated/chart" > "$tmp/compat.out" 2>&1; then
    fail "harness: compat-check detects a changed template" "exited 0"
  elif grep -q '^DIFF ' "$tmp/compat.out"; then
    pass "harness: compat-check detects a changed template"
  else
    fail "harness: compat-check detects a changed template" "no DIFF line: $(tail -n 3 "$tmp/compat.out" | tr '\n' ' ')"
  fi
}

summary() {
  echo "tests: ${PASSED} passed, ${FAILED} failed"
  [[ $FAILED -eq 0 ]]
}

# --- harness self-tests -------------------------------------------------------
nested_ok   "harness: hubble fixture renders upstream" -f ci/hubble-values.yaml
nested_fail "harness: app observability without a traces destination" \
  "No destinations found that can accept traces from the Application Observability feature" \
  -f hack/fixtures-fail/app-observability-no-traces-destination-values.yaml
compat_self_test

# --- collectors (alloy-logs only when used) ------------------------------------
check "collectors: no alloy-logs without a user"      'false' '.collectors | has("alloy-logs")' -f ci/no-pod-logs-values.yaml
check "collectors: alloy-metrics still declared"      'true'  '.collectors | has("alloy-metrics")' -f ci/no-pod-logs-values.yaml
check "collectors: user extraConfig keeps alloy-logs" 'true'  '.collectors | has("alloy-logs")' -f ci/no-pod-logs-values.yaml --set-string 'collectors.alloy-logs.extraConfig=// user'
check "collectors: remoteConfig keeps alloy-logs"     'true'  '.collectors | has("alloy-logs")' -f ci/no-pod-logs-values.yaml --set 'collectors.alloy-logs.remoteConfig.enabled=true'
check "collectors: collectorCommon extraConfig keeps alloy-logs"  'true' '.collectors | has("alloy-logs")' -f ci/no-pod-logs-values.yaml --set-string 'collectorCommon.alloy.extraConfig=// common'
check "collectors: collectorCommon remoteConfig keeps alloy-logs" 'true' '.collectors | has("alloy-logs")' -f ci/no-pod-logs-values.yaml --set 'collectorCommon.alloy.remoteConfig.enabled=true'
check "collectors: hubble alone keeps alloy-logs"     'true'  '.collectors | has("alloy-logs")' -f ci/hubble-values.yaml --set podLogsViaLoki.enabled=false
nested_ok "collectors: no-pod-logs renders upstream"  -f ci/no-pod-logs-values.yaml
nested_ok "collectors: hubble without pod logs renders upstream" -f ci/hubble-values.yaml --set podLogsViaLoki.enabled=false

# --- collectors (no CPU limits, ever - CFS throttling adds real pipeline latency
# even when average usage looks fine) --------------------------------------------
# No -f override at all for the cpu field itself: these must hold on chart defaults
# alone, since setting cpu: null only in this chart's own bundled values.yaml does
# not reliably survive deepCopy/mergeOverwrite when nothing else overrides that
# collector (see collectorAlloyBlock's unconditional base fragment).
check "collectors: alloy-metrics has no cpu limit by default"  'null' '.collectors["alloy-metrics"].alloy.resources.limits.cpu' -f ci/no-pod-logs-values.yaml
check "collectors: alloy-logs has no cpu limit by default"     'null' '.collectors["alloy-logs"].alloy.resources.limits.cpu' -f ci/app-observability-no-traces-values.yaml
check "collectors: alloy-receiver has no cpu limit by default" 'null' '.collectors["alloy-receiver"].alloy.resources.limits.cpu' -f ci/app-observability-no-traces-values.yaml
# A per-collector override can still set a real memory limit alongside the
# suppressed cpu, without resurrecting it.
check "collectors: per-collector memory override keeps cpu suppressed" 'null' '.collectors["alloy-metrics"].alloy.resources.limits.cpu' -f ci/no-pod-logs-values.yaml --set 'collectors.alloy-metrics.alloy.resources.limits.memory=3Gi'
check "collectors: per-collector memory override is applied"          '"3Gi"' '.collectors["alloy-metrics"].alloy.resources.limits.memory' -f ci/no-pod-logs-values.yaml --set 'collectors.alloy-metrics.alloy.resources.limits.memory=3Gi'

# --- destinations ----------------------------------------------------------------
F=ci/destination-passthrough-values.yaml
check "dest: extraHeaders forwarded"       '"test"'           '.destinations.gw.extraHeaders["X-Scope-OrgID"]' -f $F
check "dest: user tls kept"                '"/etc/ca/ca.crt"' '.destinations.gw.tls.caFile' -f $F
check "dest: derived tls merged"           'true'             '.destinations.gw.tls.insecureSkipVerify' -f $F
check "dest: bootstrap flag not forwarded" 'false'            '.destinations.gw | has("insecureSkipVerify")' -f $F
check "dest: customAlloyOnly dropped"      'false'            '.destinations | has("customOnly")' -f $F
check "dest: type defaults to otlp"        '"otlp"'           '.destinations.noType.type' -f $F
check "dest: basic usernameKey default"    '"username"'       '.destinations.basic.auth.usernameKey' -f $F
check "dest: basic passwordKey default"    '"apiKey"'         '.destinations.basic.auth.passwordKey' -f $F
check "dest: secret.create default"        'false'            '.destinations.basic.secret.create' -f $F
check "dest: no empty processors"          'false'            '.destinations.gw | has("processors")' -f $F
check "dest: auth.audience not forwarded"  'false'            '.destinations.gw.auth | has("audience")' -f $F --set destinations.gw.auth.type=bearerToken --set destinations.gw.auth.audience=otlp-gateway
nested_ok "dest: passthrough fixture renders upstream" -f $F

# --- podLogsViaLoki / applicationObservability / autoInstrumentation --------------
F=ci/app-observability-no-traces-values.yaml
check "app-o11y: traces toggle forwarded"        'false'            '.applicationObservability.traces.enabled' -f $F
check "app-o11y: collector stays chart-managed"  '"alloy-receiver"' '.applicationObservability.collector' -f $F
check "pod-logs: bootstrap key not forwarded"    'false'            '.podLogsViaLoki | has("dropKubeProbe")' -f $F
check "pod-logs: chart stages then user stages"  'true'             '.podLogsViaLoki.extraLogProcessingStages | test("(?s)kube-probe/.*static_labels")' -f $F
check "pod-logs: no empty destinations"          'false'            '.podLogsViaLoki | has("destinations")' -f $F
check "auto-instr: unknown key forwarded"        '"ci"'             '.autoInstrumentation.beyla.labels.source' -f $F --set-string autoInstrumentation.beyla.labels.source=ci
check "auto-instr: no empty destinations"        'false'            '.autoInstrumentation | has("destinations")' -f $F
nested_ok "app-o11y: incident config renders upstream" -f $F


F=ci/feature-passthrough-values.yaml
check "pom: probes forwarded"                 'false'        '.prometheusOperatorObjects.probes.enabled' -f $F
check "pom: serviceMonitors key forwarded"    '"30s"'        '.prometheusOperatorObjects.serviceMonitors.scrapeInterval' -f $F
check "pom: bootstrap flag not forwarded"     'false'        '.prometheusOperatorObjects | has("allowArbitraryFileAccess")' -f $F
check "pom: file access flag computed"        'true'         '.prometheusOperatorObjects.serviceMonitors.allowArbitraryFileAccess' -f $F
check "pom: label expressions merged"         '"noisy,kube-state-metrics"' '.prometheusOperatorObjects.serviceMonitors.labelExpressions | map(.values[0]) | join(",")' -f $F
check "cm: kubeletResource key forwarded"     '"test/resources"' '.clusterMetrics.kubeletResource.jobLabel' -f $F
check "cm: kubelet enabled stays computed"    'false'        '.clusterMetrics.kubelet.enabled' -f $F --set clusterMetrics.kubelet.enabled=true --set customAlloy.enabled=true --set customAlloy.kubelet.enabled=true
check "ts: other service forwarded"           'false'        '.telemetryServices.kepler.deploy' -f $F
check "ts: deploy default kept"               'false'        '.telemetryServices."node-exporter".deploy' -f $F
nested_ok "features: passthrough fixture renders upstream" -f $F

F=ci/destination-passthrough-values.yaml
check_fail "validate: pod logs naming a customAlloyOnly destination" \
  'podLogsViaLoki.destinations names "customOnly", which is a customAlloyOnly destination' \
  -f $F --set 'podLogsViaLoki.destinations={customOnly}'
check_fail "validate: cluster metrics naming a customAlloyOnly destination" \
  'clusterMetrics.destinations names "customOnly", which is a customAlloyOnly destination' \
  -f $F --set clusterMetrics.enabled=true --set 'clusterMetrics.destinations={customOnly}'
check "validate: unreferenced customAlloyOnly destination is fine" 'false' '.destinations | has("customOnly")' -f $F

### Kyverno PolicyException: legacy + CEL exceptions, rendered by this chart itself (not
### forwarded to upstream), so checked against the raw `helm template` output rather than
### the Application's valuesObject.
check_rendered() {
  local name="$1" expected="$2" expr="$3"
  shift 3
  if ! helm template "$RELEASE_NAME" "$CHART_DIR" -n "$RELEASE_NAMESPACE" "$@" > "$tmp/render.yaml" 2> "$tmp/render.err"; then
    fail "$name" "render failed: $(tail -n 3 "$tmp/render.err" | tr '\n' ' ')"
    return
  fi
  local got
  # eval-all re-emits the same collected result once per input document (a yq quirk) --
  # dedupe since every expression here evaluates to one answer across the whole stream.
  got="$(yq eval-all "$expr" "$tmp/render.yaml" 2>&1 | sort -u)"
  if [[ "$got" == "$expected" ]]; then pass "$name"; else fail "$name" "expected $expected, got $got"; fi
}

F=ci/no-pod-logs-values.yaml
check_rendered "kyverno: no PolicyException by default" '0' \
  '[select(.kind == "PolicyException")] | length' -f $F
check_rendered "kyverno: legacy + CEL exceptions both render when enabled" '2' \
  '[select(.kind == "PolicyException")] | length' -f $F --set kyverno.policyException.enabled=true
check_rendered "kyverno: legacy exception uses kyverno.io/v2" 'true' \
  '[select(.kind == "PolicyException" and .apiVersion == "kyverno.io/v2")] | length == 1' \
  -f $F --set kyverno.policyException.enabled=true
check_rendered "kyverno: CEL exception uses policies.kyverno.io/v1" 'true' \
  '[select(.kind == "PolicyException" and .apiVersion == "policies.kyverno.io/v1")] | length == 1' \
  -f $F --set kyverno.policyException.enabled=true
check_rendered "kyverno: CEL exception references the ValidatingPolicy" 'ValidatingPolicy' \
  '[select(.kind == "PolicyException" and .apiVersion == "policies.kyverno.io/v1")][0].spec.policyRefs[0].kind' \
  -f $F --set kyverno.policyException.enabled=true
check_rendered "kyverno: node-exporter name added to both exceptions" 'true' \
  '[select(.kind == "PolicyException" and .apiVersion == "kyverno.io/v2")][0].spec.match.any[0].resources.names | contains(["k8s-monitoring-node-exporter-*"])' \
  -f $F --set kyverno.policyException.enabled=true --set telemetryServices.node-exporter.deploy=true
check_rendered "kyverno: node-exporter name added to CEL match expression" 'true' \
  '[select(.kind == "PolicyException" and .apiVersion == "policies.kyverno.io/v1")][0].spec.matchConditions[0].expression | test("k8s-monitoring-node-exporter-")' \
  -f $F --set kyverno.policyException.enabled=true --set telemetryServices.node-exporter.deploy=true

summary
