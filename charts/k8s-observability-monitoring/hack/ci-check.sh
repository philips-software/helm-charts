#!/usr/bin/env bash
# All checks for this chart, in one command:
#   1. helm lint with every ci/*.yaml (ct.yaml excludes this chart, so ct never lints it);
#   2. hack/tests.sh (assertions on the rendered valuesObject);
#   3. hack/render-nested.sh with every ci/*.yaml (upstream must accept what we produce);
#   4. every hack/fixtures-fail/*.yaml must be rejected by render-nested.sh.
# Exits 1 on the first failure and names it. Runs from any cwd, takes no arguments.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

die() {
  echo "ci-check: FAILED: $*" >&2
  exit 1
}

for f in "$CHART_DIR"/ci/*.yaml; do
  name="ci/$(basename "$f")"
  helm lint "$CHART_DIR" -f "$f" > "$tmp/lint.log" 2>&1 || { cat "$tmp/lint.log" >&2; die "helm lint $name"; }
  echo "ci-check: linted   $name"
done

"$CHART_DIR/hack/tests.sh" > "$tmp/tests.log" 2>&1 || { grep -E '^FAIL' "$tmp/tests.log" >&2 || cat "$tmp/tests.log" >&2; die "hack/tests.sh"; }
echo "ci-check: $(tail -1 "$tmp/tests.log")"

for f in "$CHART_DIR"/ci/*.yaml; do
  name="ci/$(basename "$f")"
  "$CHART_DIR/hack/render-nested.sh" -f "$f" > "$tmp/nested.log" 2>&1 || { cat "$tmp/nested.log" >&2; die "render-nested $name"; }
  echo "ci-check: rendered $name"
done

for f in "$CHART_DIR"/hack/fixtures-fail/*.yaml; do
  name="hack/fixtures-fail/$(basename "$f")"
  if "$CHART_DIR/hack/render-nested.sh" -f "$f" > "$tmp/nested.log" 2>&1; then
    die "render-nested accepted $name, which must be rejected"
  fi
  echo "ci-check: rejected $name"
done

echo "ci-check: OK"
