#!/usr/bin/env bash
# Shows how the load balancer sees each server.
set -euo pipefail
cd "$(dirname "$0")"
. ./common.sh

[ -n "${tg:-}" ] || die "nothing is set up yet, run ./setup.sh"

echo "URL: ${url:-not ready}"
for n in 1 2; do
  id=server$n
  health=$(aws elbv2 describe-target-health --target-group-arn "$tg" \
    --targets "Id=${!id}" \
    --query 'TargetHealthDescriptions[0].TargetHealth.State' --output text)
  echo "Server $n (${!id}): $health"
done
