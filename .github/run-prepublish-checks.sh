#!/usr/bin/env bash
# Per-chart pre-publish gate. For every chart under <charts-path> that ships an
# executable hack/ci-check.sh, run it. A failing chart is appended to <skip-file>
# (one "<charts-path><chart>/" per line, the same form as `for d in ${CHARTS_PATH}*/`)
# so the packaging step skips it, and an ::error annotation makes it visible.
# One chart's failing checks must never block every other chart's release, so this
# script always exits 0.
#
# Usage: .github/run-prepublish-checks.sh <charts-path> <skip-file>
set -uo pipefail

charts_path="${1:?usage: run-prepublish-checks.sh <charts-path> <skip-file>}"
skip_file="${2:?usage: run-prepublish-checks.sh <charts-path> <skip-file>}"
touch "$skip_file"

for d in "${charts_path}"*/ ; do
  check="${d}hack/ci-check.sh"
  [ -x "$check" ] || continue
  echo "::group::${d}: pre-publish checks (${check})"
  if "$check"; then
    echo "::endgroup::"
    echo "${d}: pre-publish checks passed"
  else
    echo "::endgroup::"
    echo "::error::${d}: pre-publish checks failed -- skipping this chart's publish, other charts are unaffected"
    echo "$d" >> "$skip_file"
  fi
done
exit 0
