#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
# Shared helpers for the demo scripts. Sourced, not executed.
CLUSTER="${CLUSTER:-ssc-demo}"
NS="demo"
MANIFEST="k8s/deployment.yaml"
KUBECTL=(kubectl --context "kind-${CLUSTER}")

if [ -t 1 ]; then
  RED=$'\033[31m'; GREEN=$'\033[32m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
else
  RED=""; GREEN=""; BOLD=""; RESET=""
fi

# Render the sample Deployment with a different image, without editing the file.
render() {
  sed -E "s|^( *image: ).*|\1$1|" "$MANIFEST"
}

require_policy() {
  "${KUBECTL[@]}" get imagevalidatingpolicy require-signed-images >/dev/null 2>&1 \
    || { echo "Policy not found. Run: make up && make policy" >&2; exit 2; }
}
