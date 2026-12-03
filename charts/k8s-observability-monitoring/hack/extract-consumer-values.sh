#!/usr/bin/env bash
# Turns a consumer's kustomize overlay into a values file for this chart: the
# valuesObject of the overlay's single HelmApplication.
# Usage: hack/extract-consumer-values.sh <kustomize-overlay-dir> <out-file>
set -euo pipefail
overlay="$1" out="$2"
built="$(kustomize build "$overlay")"
count="$(printf '%s\n' "$built" | yq -N 'select(.kind == "HelmApplication") | .kind' | grep -c . || true)"
if [[ "$count" != "1" ]]; then
  echo "extract-consumer-values: expected exactly 1 HelmApplication in $overlay, found $count" >&2
  exit 1
fi
printf '%s\n' "$built" | yq 'select(.kind == "HelmApplication") | .spec.source.helm.valuesObject' > "$out"
