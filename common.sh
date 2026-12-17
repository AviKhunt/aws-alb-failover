# Shared by the other scripts. Resource ids are kept in .state so that
# failover.sh and cleanup.sh know what setup.sh made.

NAME=alb-lab
STATE=.state
export AWS_PAGER=""

save() {
  echo "$1='$2'" >> "$STATE"
}

die() {
  echo "error: $*" >&2
  exit 1
}

if [ -f "$STATE" ]; then
  . "./$STATE"
fi
export AWS_REGION="${region:-${AWS_REGION:-us-east-1}}"
