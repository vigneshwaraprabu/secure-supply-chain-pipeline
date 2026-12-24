#!/usr/bin/env bash
# Deploy an UNSIGNED image into the enforced namespace. Success = it is rejected.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/common.sh
. scripts/common.sh

IMAGE="${UNSIGNED_IMAGE:-docker.io/library/nginx:1.27}"

require_policy
echo "${BOLD}Deploying unsigned image: ${IMAGE}${RESET}"

# The first registry lookup can exceed the admission webhook timeout; the
# request is still rejected (fail closed), so retry to get the policy message.
for attempt in 1 2 3; do
  if out=$(render "$IMAGE" | "${KUBECTL[@]}" apply -f - 2>&1); then
    echo "${RED}UNEXPECTED: the unsigned image was admitted.${RESET}"
    echo "$out"
    exit 1
  fi
  case "$out" in
    *"context deadline exceeded"*) echo "(registry lookup timed out, retrying: attempt ${attempt})" ;;
    *) break ;;
  esac
done

# kubectl prints a long patch on updates; show only the policy's reason.
case "$out" in
  *"denied the request: "*) reason="${out#*denied the request: }" ;;
  *) reason="$out" ;;
esac
echo "  Denied by admission: ${reason}"
echo
echo "${GREEN}BLOCKED as expected: Kyverno rejected the unsigned image.${RESET}"
