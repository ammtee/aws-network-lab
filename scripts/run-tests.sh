#!/usr/bin/env bash
# shellcheck disable=SC2016  # $(hostname) is meant to run on the remote host
# Runs the connectivity and IAM tests from the README against a running lab
# and prints PASS/FAIL for each. Needs lab-output.env from create-network.sh.
# Usage: bash scripts/run-tests.sh | tee docs/test-run.txt
set -uo pipefail
export AWS_DEFAULT_REGION="${AWS_REGION:-us-east-1}"
# shellcheck source=/dev/null
source ./lab-output.env
KEY="${KEY_NAME:-network-lab-key}.pem"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=8)
JUMP=(-o "ProxyCommand=ssh -i $KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -W %h:%p ec2-user@$BASTION_IP")
pass=0; fail=0
check() { # check "name" expected(0=should succeed,1=should fail) command...
  local name="$1" expect="$2"; shift 2
  if "$@" >/tmp/out.txt 2>&1; then got=0; else got=1; fi
  if [[ $got -eq $expect ]]; then echo "PASS  $name"; pass=$((pass+1)); else echo "FAIL  $name"; fail=$((fail+1)); fi
  sed 's/^/      /' /tmp/out.txt | head -3
}

echo "Network lab tests, $(date -u '+%Y-%m-%d %H:%M UTC')"
echo "VPC $VPC_ID | bastion $BASTION_IP | private $PRIVATE_IP"
echo

check "SSH to the bastion from my IP" 0 "${SSH[@]}" "ec2-user@$BASTION_IP" 'echo "connected to $(hostname)"'
check "SSH to the private instance through the bastion" 0 "${SSH[@]}" "${JUMP[@]}" "ec2-user@$PRIVATE_IP" 'echo "connected to $(hostname)"'
check "Ping the private instance from the bastion" 0 "${SSH[@]}" "ec2-user@$BASTION_IP" "ping -c 2 -W 2 $PRIVATE_IP | tail -2"
check "Private instance can NOT reach the internet (no NAT)" 1 "${SSH[@]}" "${JUMP[@]}" "ec2-user@$PRIVATE_IP" 'curl -sS -m 6 https://aws.amazon.com -o /dev/null'
check "Bastion CAN reach the internet (IGW route)" 0 "${SSH[@]}" "ec2-user@$BASTION_IP" 'curl -sS -m 6 -o /dev/null -w "HTTP %{http_code}\n" https://aws.amazon.com'
check "Private instance has no public IP" 0 bash -c "[[ \"\$(aws ec2 describe-instances --instance-ids $PRIVATE_ID --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)\" == None ]] && echo 'PublicIpAddress: None'"
check "IMDSv2 required on the bastion" 0 bash -c "aws ec2 describe-instances --instance-ids $BASTION_ID --query 'Reservations[0].Instances[0].MetadataOptions.HttpTokens' --output text | grep -x required"

USER_ARN="$(aws iam get-user --user-name lab-operator --query User.Arn --output text 2>/dev/null)"
if [[ -n "$USER_ARN" ]]; then
  ACCT="$(aws sts get-caller-identity --query Account --output text)"
  sim() { aws iam simulate-principal-policy --policy-source-arn "$USER_ARN" --action-names ec2:StopInstances \
      --resource-arns "arn:aws:ec2:$AWS_DEFAULT_REGION:$ACCT:instance/$1" \
      --context-entries "ContextKeyName=aws:ResourceTag/Project,ContextKeyValues=$2,ContextKeyType=string" \
      --query 'EvaluationResults[0].EvalDecision' --output text; }
  d1="$(sim "$BASTION_ID" network-lab)"
  d2="$(sim i-0123456789abcdef0 production)"
  check "lab-operator CAN stop an instance tagged Project=network-lab" 0 bash -c "echo 'decision: $d1'; [[ '$d1' == allowed ]]"
  check "lab-operator can NOT stop an instance with another tag" 0 bash -c "echo 'decision: $d2'; [[ '$d2' == implicitDeny ]]"
fi

echo
echo "$pass passed, $fail failed"
