#!/usr/bin/env bash
# Two-stage render: this chart, then the upstream grafana/k8s-monitoring chart with
# the valuesObject this chart produces. The upstream chart runs its own validations
# here, which otherwise only surface as an Argo CD ComparisonError after deploying.
#
# Usage: hack/render-nested.sh [helm template args...]   e.g. -f my-values.yaml
# Exit code: non-zero if either stage fails; the failing stage's message is on stderr.
# Run this before every helm upgrade of a consumer.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
source "$CHART_DIR/hack/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! render_bootstrap "$CHART_DIR" "$tmp/bootstrap.yaml" "$@"; then
  echo "render-nested: stage 1 (k8s-observability-monitoring) failed" >&2
  exit 1
fi
values_object "$tmp/bootstrap.yaml" "$tmp/values-object.yaml"
version="$(target_revision "$tmp/bootstrap.yaml")"
upstream="$(fetch_upstream "$version")"

if ! helm template k8s-monitoring "$upstream" -n "$RELEASE_NAMESPACE" \
    -f "$tmp/values-object.yaml" > "$tmp/nested.yaml"; then
  echo "render-nested: stage 2 (upstream k8s-monitoring ${version}) failed" >&2
  exit 1
fi
echo "render-nested: OK (k8s-monitoring ${version}, $(grep -c '^kind:' "$tmp/nested.yaml") objects)"
