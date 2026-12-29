#!/usr/bin/env bash
# Deletes everything tagged Project=network-lab, in the order AWS needs:
# instances -> security groups -> subnets and route tables -> internet gateway -> VPC.
set -euo pipefail
export AWS_DEFAULT_REGION="${AWS_REGION:-us-east-1}"
F="Name=tag:Project,Values=network-lab"
log() { echo "==> $*"; }

INSTANCES=$(aws ec2 describe-instances --filters "$F" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
if [[ -n "$INSTANCES" ]]; then
  log "Terminating $INSTANCES"
  # shellcheck disable=SC2086
  aws ec2 terminate-instances --instance-ids $INSTANCES >/dev/null
  # shellcheck disable=SC2086
  aws ec2 wait instance-terminated --instance-ids $INSTANCES
fi

for VPC in $(aws ec2 describe-vpcs --filters "$F" --query 'Vpcs[].VpcId' --output text); do
  log "Cleaning $VPC"
  for SG in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC" \
      --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    # rules that point at another SG have to go before that SG can be deleted
    aws ec2 revoke-security-group-ingress --group-id "$SG" \
      --ip-permissions "$(aws ec2 describe-security-groups --group-ids "$SG" --query 'SecurityGroups[0].IpPermissions')" >/dev/null 2>&1 || true
  done
  for SG in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC" \
      --query "SecurityGroups[?GroupName!='default'].GroupId" --output text); do
    aws ec2 delete-security-group --group-id "$SG"
  done
  for SUB in $(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC" --query 'Subnets[].SubnetId' --output text); do
    aws ec2 delete-subnet --subnet-id "$SUB"
  done
  # shellcheck disable=SC2016  # backticks are a JMESPath literal, not shell
  for RT in $(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$VPC" \
      --query 'RouteTables[?Associations[0].Main!=`true`].RouteTableId' --output text); do
    aws ec2 delete-route-table --route-table-id "$RT"
  done
  for IGW in $(aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$VPC" \
      --query 'InternetGateways[].InternetGatewayId' --output text); do
    aws ec2 detach-internet-gateway --internet-gateway-id "$IGW" --vpc-id "$VPC"
    aws ec2 delete-internet-gateway --internet-gateway-id "$IGW"
  done
  aws ec2 delete-vpc --vpc-id "$VPC"
done

log "Lab removed. The key pair is kept; delete it with: aws ec2 delete-key-pair --key-name network-lab-key"
