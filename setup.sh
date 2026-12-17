#!/usr/bin/env bash
# Creates two nginx servers and puts an Application Load Balancer in front.
set -euo pipefail
cd "$(dirname "$0")"
. ./common.sh

TYPE=t3.micro
AMI=resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64

[ ! -f "$STATE" ] || die "$STATE already exists, run ./cleanup.sh first"
aws sts get-caller-identity > /dev/null || die "not signed in to AWS"
save region "$AWS_REGION"

vpc=$(aws ec2 describe-vpcs --filters Name=is-default,Values=true \
  --query 'Vpcs[0].VpcId' --output text)
[ "$vpc" != "None" ] || die "no default VPC in $AWS_REGION"

# An ALB needs subnets in two zones. Some zones don't have t3.micro
# (one of the us-east-1 zones, for example), so only look at those that do.
zones=$(aws ec2 describe-instance-type-offerings \
  --location-type availability-zone \
  --filters "Name=instance-type,Values=$TYPE" \
  --query 'InstanceTypeOfferings[].Location' --output text | tr '\t' ',')
read -r subnet1 subnet2 <<< "$(aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=$vpc" Name=default-for-az,Values=true \
    "Name=availability-zone,Values=$zones" \
  --query 'sort_by(Subnets, &AvailabilityZone)[:2].SubnetId' --output text)"
[ -n "$subnet2" ] || die "need default subnets in two zones"

echo "Security groups"
alb_sg=$(aws ec2 create-security-group --group-name "$NAME-alb" \
  --description "HTTP from anywhere" --vpc-id "$vpc" \
  --query GroupId --output text)
save alb_sg "$alb_sg"
aws ec2 authorize-security-group-ingress --group-id "$alb_sg" \
  --protocol tcp --port 80 --cidr 0.0.0.0/0 > /dev/null

# The servers only take traffic from the load balancer. No SSH either.
web_sg=$(aws ec2 create-security-group --group-name "$NAME-web" \
  --description "HTTP from the load balancer" --vpc-id "$vpc" \
  --query GroupId --output text)
save web_sg "$web_sg"
aws ec2 authorize-security-group-ingress --group-id "$web_sg" \
  --protocol tcp --port 80 --source-group "$alb_sg" > /dev/null

launch() {
  aws ec2 run-instances --image-id "$AMI" --instance-type "$TYPE" \
    --subnet-id "$2" --security-group-ids "$web_sg" \
    --associate-public-ip-address \
    --metadata-options HttpTokens=required \
    --user-data "$(sed "s/__N__/$1/" user-data.sh)" \
    --tag-specifications \
      "ResourceType=instance,Tags=[{Key=Name,Value=$NAME-server-$1}]" \
    --query 'Instances[0].InstanceId' --output text
}

echo "EC2 instances"
server1=$(launch 1 "$subnet1")
save server1 "$server1"
server2=$(launch 2 "$subnet2")
save server2 "$server2"
aws ec2 wait instance-running --instance-ids "$server1" "$server2"

echo "Target group"
tg=$(aws elbv2 create-target-group --name "$NAME-tg" \
  --protocol HTTP --port 80 --vpc-id "$vpc" \
  --health-check-path /health.html \
  --health-check-interval-seconds 10 --health-check-timeout-seconds 5 \
  --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --query 'TargetGroups[0].TargetGroupArn' --output text)
save tg "$tg"
aws elbv2 register-targets --target-group-arn "$tg" \
  --targets "Id=$server1" "Id=$server2"

echo "Load balancer (takes a few minutes)"
alb=$(aws elbv2 create-load-balancer --name "$NAME" --type application \
  --subnets "$subnet1" "$subnet2" --security-groups "$alb_sg" \
  --query 'LoadBalancers[0].LoadBalancerArn' --output text)
save alb "$alb"
aws elbv2 wait load-balancer-available --load-balancer-arns "$alb"
aws elbv2 create-listener --load-balancer-arn "$alb" \
  --protocol HTTP --port 80 \
  --default-actions "Type=forward,TargetGroupArn=$tg" > /dev/null

echo "Waiting for both servers to pass the health check"
aws elbv2 wait target-in-service --target-group-arn "$tg" \
  --targets "Id=$server1" "Id=$server2"

dns=$(aws elbv2 describe-load-balancers --load-balancer-arns "$alb" \
  --query 'LoadBalancers[0].DNSName' --output text)
save url "http://$dns"

echo
echo "Ready: http://$dns"
