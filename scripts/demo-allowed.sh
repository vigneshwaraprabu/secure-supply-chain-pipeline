#!/usr/bin/env bash
# Deploy the image built and signed by this repository's workflow. Success = it runs.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/common.sh
. scripts/common.sh

IMAGE="${SIGNED_IMAGE:-ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest}"

require_policy
echo "${BOLD}Deploying signed image: ${IMAGE}${RESET}"
render "$IMAGE" | "${KUBECTL[@]}" apply -f -

"${KUBECTL[@]}" -n "$NS" rollout status deployment/ssc-app --timeout=120s
echo
echo "Image the cluster is running (tag rewritten to a verified digest):"
"${KUBECTL[@]}" -n "$NS" get pods -l app=ssc-app \
  -o jsonpath='  {.items[0].spec.containers[0].image}{"\n"}'

echo
echo "Calling the app:"
"${KUBECTL[@]}" -n "$NS" port-forward deployment/ssc-app 18080:8080 >/dev/null 2>&1 &
pf=$!
trap 'kill $pf 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do
  curl -fs localhost:18080/version >/dev/null 2>&1 && break
  sleep 0.5
done
curl -fs localhost:18080/version | sed 's/^/  /'
echo
echo "${GREEN}ALLOWED as expected: the signed image is running.${RESET}"
