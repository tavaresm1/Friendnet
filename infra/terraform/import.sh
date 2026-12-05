#!/usr/bin/env bash
# Adopt the ALREADY-RUNNING FriendNet hub into Terraform state.
#
# Run this ONCE, in infra/terraform, before any apply. It creates nothing and
# changes nothing in AWS - it only teaches Terraform about what already exists.
# Afterwards `terraform plan` must report no changes to the imported resources.
#
#   ./import.sh && terraform plan
#
# Resources NOT imported (they genuinely do not exist yet and apply will create
# them): the S3 backup bucket and its settings, the inline backup IAM policy,
# and the three CloudWatch alarms.
set -Eeuo pipefail

cd "$(dirname "$0")"

INSTANCE_ID="i-0489fccf3bd48b989"
SG_ID="sg-0f212408a3b0a2c2d"
EIP_ALLOC_ID="eipalloc-008bb9dcc3c879a57"
ROLE_NAME="EC2-SSM-FriendnetHub"
PROFILE_NAME="EC2-SSM-FriendnetHub-Profile"
SSM_POLICY_ARN="arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"

terraform init -input=false

imported() { terraform state list 2>/dev/null | grep -qx "$1"; }

adopt() {
  local addr="$1" id="$2"
  if imported "$addr"; then
    echo "already in state, skipping: $addr"
  else
    echo "importing $addr <- $id"
    terraform import -input=false "$addr" "$id"
  fi
}

adopt aws_security_group.hub                    "$SG_ID"
adopt aws_iam_role.hub                           "$ROLE_NAME"
adopt aws_iam_instance_profile.hub               "$PROFILE_NAME"
adopt aws_iam_role_policy_attachment.ssm_core    "${ROLE_NAME}/${SSM_POLICY_ARN}"
adopt aws_instance.hub                           "$INSTANCE_ID"
adopt aws_eip.hub                                "$EIP_ALLOC_ID"

echo
echo "Import done. Now run:  terraform plan"
echo "Expected: only the S3 bucket, backup IAM policy and 3 alarms to be ADDED."
echo "If it proposes changing or replacing the instance, SG or EIP - stop and"
echo "reconcile the code with reality instead of applying."
