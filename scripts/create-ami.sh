#!/usr/bin/env bash
# Turn the stopped AMI build instance into the web tier's AMI and print its ID.
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""  # print AWS CLI output directly instead of opening a pager

export AWS_REGION=$(terraform -chdir=terraform output -raw region)
instance_id=$(terraform -chdir=terraform output -raw ami_build_instance_id)

echo "Waiting for $instance_id to stop..." >&2
aws ec2 wait instance-stopped --instance-ids "$instance_id"

# The console log can lag a minute or two behind the shutdown, so retry for up to 3 minutes.
ready=false
for _ in {1..18}; do
  if aws ec2 get-console-output --instance-id "$instance_id" --output text \
       | grep -q LAMP_AMI_BUILD_READY; then
    ready=true; break
  fi
  sleep 10
done
if [[ "$ready" != true ]]; then
  echo "Build success marker not found. Check the instance's system log." >&2
  exit 1
fi

# Tag the AMI and its snapshot so storage costs show up under the project tag.
tags="Tags=[{Key=Project,Value=sc-lb},{Key=Environment,Value=demo}]"
ami=$(aws ec2 create-image --instance-id "$instance_id" \
  --name "sc-lb-lamp-ami-$instance_id" \
  --tag-specifications "ResourceType=image,$tags" "ResourceType=snapshot,$tags" \
  --query ImageId --output text)

echo "Waiting for $ami..." >&2
aws ec2 wait image-available --image-ids "$ami"
echo "$ami"
