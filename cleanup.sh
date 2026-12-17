#!/usr/bin/env bash
# Deletes everything setup.sh made. Also works if setup stopped halfway.
set -euo pipefail
cd "$(dirname "$0")"
. ./common.sh

[ -f "$STATE" ] || die "no $STATE file, nothing to delete"

if [ -n "${alb:-}" ]; then
  echo "Load balancer"
  aws elbv2 delete-load-balancer --load-balancer-arn "$alb"
  aws elbv2 wait load-balancers-deleted --load-balancer-arns "$alb"
fi
if [ -n "${tg:-}" ]; then
  echo "Target group"
  aws elbv2 delete-target-group --target-group-arn "$tg"
fi

ids="${server1:-} ${server2:-}"
if [ -n "${ids// /}" ]; then
  echo "EC2 instances"
  # $ids is left unquoted so each id is its own argument
  aws ec2 terminate-instances --instance-ids $ids > /dev/null
  aws ec2 wait instance-terminated --instance-ids $ids
fi

# AWS holds on to the load balancer's network interfaces for a while after
# it's gone, and the groups can't be deleted until those are released.
delete_group() {
  local out
  for _ in $(seq 20); do
    if out=$(aws ec2 delete-security-group --group-id "$1" 2>&1); then
      return
    fi
    # already deleted by an earlier run
    case "$out" in *InvalidGroup.NotFound*) return ;; esac
    sleep 15
  done
  die "could not delete security group $1"
}

echo "Security groups"
if [ -n "${web_sg:-}" ]; then delete_group "$web_sg"; fi
if [ -n "${alb_sg:-}" ]; then delete_group "$alb_sg"; fi

rm "$STATE"
echo "All gone"
