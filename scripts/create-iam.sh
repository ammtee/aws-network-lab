#!/usr/bin/env bash
# Creates a lab operator user and group that can only look at EC2 and
# start/stop/reboot instances tagged Project=network-lab.
set -euo pipefail
GROUP="network-lab-operators"
USER_NAME="${1:-lab-operator}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"

aws iam get-group --group-name "$GROUP" >/dev/null 2>&1 || aws iam create-group --group-name "$GROUP" >/dev/null
aws iam put-group-policy --group-name "$GROUP" --policy-name network-lab-operator \
  --policy-document "file://$DIR/iam/lab-operator-policy.json"

aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1 || aws iam create-user --user-name "$USER_NAME" >/dev/null
aws iam add-user-to-group --group-name "$GROUP" --user-name "$USER_NAME"

echo "User $USER_NAME is in $GROUP."
echo "Give it a console password in IAM (with 'must change at next sign-in') to test the limits."
