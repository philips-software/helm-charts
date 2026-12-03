#!/usr/bin/env bash
# Backwards-compatibility gate: renders an old version of this chart and the
# working tree with the same values and fails on any semantic difference
# (comments and key order are ignored).
#
# Usage: hack/compat-check.sh <old-git-ref|old-chart-dir> [values-files...]
#   No values files given: the default values plus every ci/*.yaml of the OLD chart.
#   CORPUS_DIR=<dir>: additionally every <dir>/*.yaml (e.g. consumer values that
#   must not be committed to this public repo).
# Output per file: OK | DIFF (+ diff) | BOTH-FAIL (both renders error) | ONE-FAIL.
# Exit 1 on any DIFF or ONE-FAIL.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib.sh
source "$CHART_DIR/hack/lib.sh"

old="${1:?usage: compat-check.sh <old-git-ref|old-chart-dir> [values-files...]}"
shift

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ -d "$old" ]]; then
  old_dir="$(cd "$old" && pwd)"
else
  repo_root="$(git -C "$CHART_DIR" rev-parse --show-toplevel)"
  chart_path="$(git -C "$CHART_DIR" rev-parse --show-prefix)"
  chart_path="${chart_path%/}"
  mkdir -p "$tmp/old"
  git -C "$repo_root" archive "$old" "$chart_path" | tar -x -C "$tmp/old"
  old_dir="$tmp/old/$chart_path"
fi

files=("$@")
if [[ ${#files[@]} -eq 0 ]]; then
  files=("(defaults)")
  for f in "$old_dir"/ci/*.yaml; do [[ -e "$f" ]] && files+=("$f"); done
fi
if [[ -n "${CORPUS_DIR:-}" ]]; then
  for f in "$CORPUS_DIR"/*.yaml; do [[ -e "$f" ]] && files+=("$f"); done
fi

normalise() { yq -P '... comments="" | sort_keys(..)' "$1"; }

failures=0
for f in "${files[@]}"; do
  args=()
  [[ "$f" != "(defaults)" ]] && args=(-f "$f")
  label="${f#"$tmp"/old/}"
  old_ok=0 new_ok=0
  render_bootstrap "$old_dir" "$tmp/old.yaml" ${args[@]+"${args[@]}"} 2> "$tmp/old.err" || old_ok=1
  render_bootstrap "$CHART_DIR" "$tmp/new.yaml" ${args[@]+"${args[@]}"} 2> "$tmp/new.err" || new_ok=1
  if [[ $old_ok -ne 0 && $new_ok -ne 0 ]]; then
    echo "BOTH-FAIL $label"
    continue
  fi
  if [[ $old_ok -ne $new_ok ]]; then
    echo "ONE-FAIL $label (old rc=$old_ok, new rc=$new_ok)"
    cat "$tmp/old.err" "$tmp/new.err" >&2
    failures=$((failures + 1))
    continue
  fi
  if diff -u <(normalise "$tmp/old.yaml") <(normalise "$tmp/new.yaml") > "$tmp/diff"; then
    echo "OK $label"
  else
    echo "DIFF $label"
    cat "$tmp/diff"
    failures=$((failures + 1))
  fi
done

echo "compat-check: ${#files[@]} file(s), ${failures} failure(s)"
[[ $failures -eq 0 ]]
