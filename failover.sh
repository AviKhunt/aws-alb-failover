#!/usr/bin/env bash
# Sends requests through the load balancer, stops one server partway
# through, and checks that the other server takes over.
# Usage: ./failover.sh [1|2]   (which server to stop, 1 if left out)
set -euo pipefail
cd "$(dirname "$0")"
. ./common.sh

[ -n "${url:-}" ] || die "nothing is set up yet, run ./setup.sh"
n=${1:-1}
case "$n" in
  1) victim=$server1 other=2 ;;
  2) victim=$server2 other=1 ;;
  *) die "pick server 1 or 2" ;;
esac

health_of() {
  aws elbv2 describe-target-health --target-group-arn "$tg" \
    --targets "Id=$1" \
    --query 'TargetHealthDescriptions[0].TargetHealth.State' --output text
}

# A server still starting up from an earlier run can't show a failover,
# so both have to be healthy first.
for id in "$server1" "$server2"; do
  health=$(health_of "$id")
  if [ "$health" != healthy ]; then
    die "$id is $health, wait until ./status.sh shows both healthy"
  fi
done

total=0
ok=0
code=
body=

hit() {
  local out
  out=$(curl -s -m 5 -w '\n%{http_code}' "$url" || true)
  code=${out##*$'\n'}
  body=$(sed 's/<[^>]*>//g' <<< "${out%$'\n'*}" | head -n 1)
  total=$((total + 1))
  if [ "$code" = 200 ]; then ok=$((ok + 1)); fi
  echo "$(date +%T)  $code  $body"
}

echo "== Both servers running"
for _ in $(seq 10); do
  hit
  sleep 0.5
done

echo
echo "== Stopping server $n ($victim)"

# From here on the server gets started again however the script ends,
# Ctrl+C included. AWS won't start it until it has finished stopping.
restart() {
  echo "Starting server $n again"
  aws ec2 wait instance-stopped --instance-ids "$victim"
  aws ec2 start-instances --instance-ids "$victim" > /dev/null
}
trap restart EXIT
trap 'exit 130' INT TERM HUP

aws ec2 stop-instances --instance-ids "$victim" > /dev/null
stopped_at=$(date +%s)

# Done once server $other has answered 10 requests in a row with server $n
# fully stopped. The load balancer can still send a request or two to a
# stopped server for a few seconds, so a miss starts the count over.
state=stopping
health=healthy
streak=0
back_at=
while [ "$streak" -lt 10 ]; do
  if [ $(( $(date +%s) - stopped_at )) -gt 180 ]; then
    die "traffic was still failing 3 minutes after the stop"
  fi

  hit
  if [ "$state" = stopped ] && [ "$code" = 200 ] && [ "$body" = "Server $other" ]; then
    if [ "$streak" = 0 ]; then back_at=$(date +%s); fi
    streak=$((streak + 1))
  else
    streak=0
  fi

  if [ "$state" != stopped ]; then
    state=$(aws ec2 describe-instances --instance-ids "$victim" \
      --query 'Reservations[0].Instances[0].State.Name' --output text)
    if [ "$state" = stopped ]; then echo "-- EC2 reports server $n as stopped"; fi
  fi
  if [ "$health" = healthy ]; then
    health=$(health_of "$victim")
    if [ "$health" != healthy ]; then echo "-- load balancer lists server $n as $health"; fi
  fi
  sleep 0.5
done

echo
echo "$ok of $total requests answered, $((total - ok)) failed"
echo "Server $other answered every request from $((back_at - stopped_at)) seconds after the stop"
