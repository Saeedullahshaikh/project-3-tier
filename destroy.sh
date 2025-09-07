#!/usr/bin/env bash
set -euo pipefail
REGION="${REGION:-ap-south-1}"
TAG_PREFIX="${TAG_PREFIX:-three-tier-demo}"
KEY_NAME="${KEY_NAME:-three-tier-demo-key}"

echo "[INFO] Finding instances by tag..."
IDS=$(aws ec2 describe-instances --region "$REGION" --filters "Name=tag:Name,Values=${TAG_PREFIX}-db,${TAG_PREFIX}-app,${TAG_PREFIX}-web" --query "Reservations[].Instances[].InstanceId" --output text || true)

if [ -n "$IDS" ]; then
  echo "[INFO] Terminating: $IDS"
  aws ec2 terminate-instances --region "$REGION" --instance-ids $IDS >/dev/null
  aws ec2 wait instance-terminated --region "$REGION" --instance-ids $IDS
else
  echo "[INFO] No instances found."
fi

# delete security groups (ignore errors)
for sg_suffix in web-sg app-sg db-sg; do
  name="${TAG_PREFIX}-${sg_suffix}"
  GID=$(aws ec2 describe-security-groups --region "$REGION" --filters "Name=group-name,Values=${name}" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || true)
  if [[ -n "$GID" && "$GID" != "None" ]]; then
    echo "[INFO] Deleting SG $name ($GID) ..."
    aws ec2 delete-security-group --region "$REGION" --group-id "$GID" || echo "Could not delete $GID (in use?)"
  fi
done

# optionally delete keypair from AWS (uncomment if you want)
# aws ec2 delete-key-pair --region "$REGION" --key-name "$KEY_NAME" || true
# rm -f "${KEY_NAME}.pem"  # remove local key if you created it

echo "[INFO] Cleanup complete."