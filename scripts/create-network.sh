#!/usr/bin/env bash
# Builds the lab VPC with the AWS CLI:
#   10.0.0.0/16 VPC
#   10.0.1.0/24 public subnet  -> route table with 0.0.0.0/0 to the internet gateway
#   10.0.2.0/24 private subnet -> route table with only the local route
# Plus two security groups and two EC2 instances (bastion + private).
# Everything is tagged Project=network-lab so teardown.sh can find it.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
KEY_NAME="${KEY_NAME:-network-lab-key}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.micro}"
TAG="Project=network-lab"
export AWS_DEFAULT_REGION="$REGION"

tags() { echo "ResourceType=$1,Tags=[{Key=Project,Value=network-lab},{Key=Name,Value=$2}]"; }
log() { echo "==> $*"; }

MY_IP="${MY_IP:-$(curl -s https://checkip.amazonaws.com)}"
log "Your public IP is $MY_IP. SSH to the bastion will be allowed from $MY_IP/32 only."

AZ="$(aws ec2 describe-availability-zones --query 'AvailabilityZones[0].ZoneName' --output text)"

log "VPC"
VPC_ID=$(aws ec2 create-vpc --cidr-block 10.0.0.0/16 \
  --tag-specifications "$(tags vpc lab-vpc)" --query Vpc.VpcId --output text)
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'

log "Subnets in $AZ"
PUB_SUBNET=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.1.0/24 --availability-zone "$AZ" \
  --tag-specifications "$(tags subnet lab-public)" --query Subnet.SubnetId --output text)
PRIV_SUBNET=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.2.0/24 --availability-zone "$AZ" \
  --tag-specifications "$(tags subnet lab-private)" --query Subnet.SubnetId --output text)
aws ec2 modify-subnet-attribute --subnet-id "$PUB_SUBNET" --map-public-ip-on-launch

log "Internet gateway"
IGW_ID=$(aws ec2 create-internet-gateway \
  --tag-specifications "$(tags internet-gateway lab-igw)" --query InternetGateway.InternetGatewayId --output text)
aws ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID"

log "Route tables"
PUB_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications "$(tags route-table lab-public-rt)" --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id "$PUB_RT" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null
aws ec2 associate-route-table --route-table-id "$PUB_RT" --subnet-id "$PUB_SUBNET" >/dev/null

PRIV_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" \
  --tag-specifications "$(tags route-table lab-private-rt)" --query RouteTable.RouteTableId --output text)
aws ec2 associate-route-table --route-table-id "$PRIV_RT" --subnet-id "$PRIV_SUBNET" >/dev/null
# No 0.0.0.0/0 route here on purpose. A NAT gateway would cost money all month for a lab.

log "Security groups"
BASTION_SG=$(aws ec2 create-security-group --vpc-id "$VPC_ID" --group-name lab-bastion-sg \
  --description "SSH from my IP only" --tag-specifications "$(tags security-group lab-bastion-sg)" \
  --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$BASTION_SG" \
  --protocol tcp --port 22 --cidr "$MY_IP/32" >/dev/null

PRIV_SG=$(aws ec2 create-security-group --vpc-id "$VPC_ID" --group-name lab-private-sg \
  --description "SSH and ping from the bastion SG only" --tag-specifications "$(tags security-group lab-private-sg)" \
  --query GroupId --output text)
aws ec2 authorize-security-group-ingress --group-id "$PRIV_SG" \
  --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,UserIdGroupPairs=[{GroupId=$BASTION_SG}]" \
                   "IpProtocol=icmp,FromPort=-1,ToPort=-1,UserIdGroupPairs=[{GroupId=$BASTION_SG}]" >/dev/null

log "Key pair: $KEY_NAME"
if ! aws ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
  aws ec2 create-key-pair --key-name "$KEY_NAME" --tag-specifications "$(tags key-pair "$KEY_NAME")" \
    --query KeyMaterial --output text > "$KEY_NAME.pem"
  chmod 400 "$KEY_NAME.pem"
  echo "Saved $KEY_NAME.pem (it's in .gitignore, never commit it)"
fi

AMI=$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
  --query Parameter.Value --output text)

log "EC2 instances ($INSTANCE_TYPE, Amazon Linux 2023)"
BASTION_ID=$(aws ec2 run-instances --image-id "$AMI" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" \
  --subnet-id "$PUB_SUBNET" --security-group-ids "$BASTION_SG" \
  --metadata-options HttpTokens=required \
  --tag-specifications "$(tags instance lab-bastion)" --query 'Instances[0].InstanceId' --output text)
PRIV_ID=$(aws ec2 run-instances --image-id "$AMI" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" \
  --subnet-id "$PRIV_SUBNET" --security-group-ids "$PRIV_SG" --no-associate-public-ip-address \
  --metadata-options HttpTokens=required \
  --tag-specifications "$(tags instance lab-private)" --query 'Instances[0].InstanceId' --output text)
aws ec2 wait instance-running --instance-ids "$BASTION_ID" "$PRIV_ID"

BASTION_IP=$(aws ec2 describe-instances --instance-ids "$BASTION_ID" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
PRIV_IP=$(aws ec2 describe-instances --instance-ids "$PRIV_ID" \
  --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)

cat > lab-output.env <<OUT
VPC_ID=$VPC_ID
PUB_SUBNET=$PUB_SUBNET
PRIV_SUBNET=$PRIV_SUBNET
IGW_ID=$IGW_ID
BASTION_ID=$BASTION_ID
PRIVATE_ID=$PRIV_ID
BASTION_IP=$BASTION_IP
PRIVATE_IP=$PRIV_IP
OUT

log "Done ($TAG)."
echo "Bastion: ssh -i $KEY_NAME.pem ec2-user@$BASTION_IP"
echo "Private: ssh -i $KEY_NAME.pem -J ec2-user@$BASTION_IP ec2-user@$PRIV_IP"
echo "When you finish: ./scripts/teardown.sh"
