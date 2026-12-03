# shellcheck shell=bash
# Shared helpers for the hack/ scripts. Source it; don't execute it.

RELEASE_NAME="k8s-observability-monitoring"
RELEASE_NAMESPACE="k8s-observability-monitoring"

# render_bootstrap <chart-dir> <out-file> [helm-args...]
# Renders this (bootstrap) chart. Returns helm's exit code; stderr is untouched.
render_bootstrap() {
  local chart_dir="$1" out="$2"
  shift 2
  helm template "$RELEASE_NAME" "$chart_dir" -n "$RELEASE_NAMESPACE" "$@" > "$out"
}

# values_object <rendered-file> <out-file>
# Extracts the valuesObject the bootstrap chart hands to the upstream chart.
values_object() {
  yq 'select(.kind == "Application" and .metadata.name == "k8s-monitoring") | .spec.source.helm.valuesObject' "$1" > "$2"
}

# target_revision <rendered-file>
# Prints the upstream k8s-monitoring chart version the Application pins.
target_revision() {
  yq 'select(.kind == "Application" and .metadata.name == "k8s-monitoring") | .spec.source.targetRevision' "$1"
}

# fetch_upstream <version>
# Prints the unpacked upstream chart dir, downloading it on first use.
# K8S_MONITORING_REPO_URL overrides the repo (used to simulate a download failure).
fetch_upstream() {
  local version="$1"
  local parent="${XDG_CACHE_HOME:-$HOME/.cache}/k8s-observability-monitoring/k8s-monitoring-${version}"
  if [[ ! -f "$parent/k8s-monitoring/Chart.yaml" ]]; then
    rm -rf "$parent"
    mkdir -p "$parent"
    if ! helm pull k8s-monitoring \
        --repo "${K8S_MONITORING_REPO_URL:-https://grafana.github.io/helm-charts}" \
        --version "$version" --untar --untardir "$parent" >&2; then
      rm -rf "$parent"
      echo "fetch_upstream: could not download k8s-monitoring ${version}" >&2
      return 1
    fi
  fi
  echo "$parent/k8s-monitoring"
}
