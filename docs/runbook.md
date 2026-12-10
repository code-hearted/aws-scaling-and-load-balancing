# Deploy, test and remove the project

Run from the extracted repository root using Bash, Terraform 1.9 or later in the 1.x series, AWS CLI v2 (2.32 or later if you sign in with `aws login`), Python 3.9 or later and curl. Use a dedicated AWS account and the AWS CLI profile for your existing admin role. This deployment creates billable resources. Use one working copy throughout. Local Terraform state is gitignored and required for teardown. For a shared deployment, configure a protected remote backend with locking before the first apply.

## 1. Select your existing AWS admin role

Use the AWS CLI profile you already use to access the target account as admin. Replace the example profile name with your actual local profile name. Sign in using your usual method, such as `aws login` or `aws sso login`.

```bash
aws configure list-profiles
export AWS_PROFILE=your-admin-profile
export AWS_REGION=eu-west-2
aws sts get-caller-identity --query '{Account:Account,Identity:Arn}' --output table
```

Confirm the account and admin role ARN before applying. Use the same profile and region in both terminals throughout the deployment and teardown. Auto Scaling and ELB use their standard AWS service-linked roles. On first use in a new account, AWS may need permission to create them.

## 2. Build the source instance

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
```

Edit `terraform/terraform.tfvars`. Replace the example address with the public IPv4 /32 of the computer running curl and the stress test, and use the same region as `AWS_REGION`. Leave `create_ami_build_instance = true` and `web_ami_id = null`.

```bash
terraform -chdir=terraform init -lockfile=readonly
terraform -chdir=terraform fmt -check -recursive
terraform -chdir=terraform validate
terraform -chdir=terraform test
terraform -chdir=terraform plan -out=build.tfplan
terraform -chdir=terraform apply build.tfplan
```

### Create the AMI

The AMI build instance installs the stack, tests the page and powers itself off. This takes a few minutes. Wait for it to stop.

```bash
export AWS_REGION=$(terraform -chdir=terraform output -raw region)
ID=$(terraform -chdir=terraform output -raw ami_build_instance_id)
aws ec2 wait instance-stopped --instance-ids "$ID"
```

The waiter gives up after 10 minutes. If it times out, run it again.

Check the build result in the console log before you capture the image.

```bash
aws ec2 get-console-output --instance-id "$ID" --output text | grep LAMP_AMI_BUILD
```

`LAMP_AMI_BUILD_READY` means the build passed. `LAMP_AMI_BUILD_FAILED at line N` names the failing line of `scripts/ami-build-user-data.sh.tftpl`. The console log can lag a minute or two behind the shutdown, so if the command prints nothing, wait and run it again.

Create the AMI from the stopped instance. Both the image and its snapshot get the project tags, so their storage cost appears under `Project=sc-lb`.

```bash
TAGS='Tags=[{Key=Project,Value=sc-lb},{Key=Environment,Value=demo}]'
AMI_ID=$(aws ec2 create-image --instance-id "$ID" \
  --name "sc-lb-lamp-ami-$ID" \
  --tag-specifications "ResourceType=image,$TAGS" "ResourceType=snapshot,$TAGS" \
  --query ImageId --output text)
aws ec2 wait image-available --image-ids "$AMI_ID"
aws ec2 describe-images --owners self --image-ids "$AMI_ID" \
  --query 'Images[0].{Image:ImageId,State:State,Public:Public,Name:Name}' --output table
```

Confirm `available` and `Public=False`. `scripts/create-ami.sh` runs these same steps in one go, with retries for the console log, if you prefer a single command. After fixing the cause, use a reviewed replacement plan with `-replace='aws_instance.ami_build[0]'` to rebuild. The AMI build instance has no inbound access.

## 3. Deploy private web instances

In the same tfvars file, set `create_ami_build_instance = false` and set `web_ami_id` to the quoted value of `$AMI_ID`, for example `web_ami_id = "ami-0123456789abcdef0"`. Keep the existing region and CIDR. The plan should remove the temporary AMI build instance and create the load balancer, target group, listener, launch template, Auto Scaling group, scaling policy and alarms.

Or make both edits with `sed` (`-i.bak` works with both GNU and macOS sed and keeps a backup):

```bash
sed -i.bak \
  -e 's/^create_ami_build_instance *=.*/create_ami_build_instance = false/' \
  -e "s/^web_ami_id *=.*/web_ami_id = \"$AMI_ID\"/" \
  terraform/terraform.tfvars
grep -E '^(create_ami_build_instance|web_ami_id)' terraform/terraform.tfvars
```

```bash
terraform -chdir=terraform plan -out=asg-alb.tfplan
terraform -chdir=terraform apply asg-alb.tfplan
ALB=$(terraform -chdir=terraform output -raw alb_dns)
ASG=$(terraform -chdir=terraform output -raw asg_name)
TG=$(terraform -chdir=terraform output -raw target_group_arn)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State]' --output table
aws ec2 describe-instances --filters "Name=tag:aws:autoscaling:groupName,Values=$ASG" \
  'Name=instance-state-name,Values=running' \
  --query 'Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone,SubnetId,PublicIpAddress]' --output table
for n in {1..12}; do curl --fail --max-time 5 --silent --show-error "http://$ALB/index.php"; done
```

Expect two healthy targets in different zones, blank public IP fields, and responses showing the instance ID, Region and zone. A short response sample need not alternate in a fixed order.

## 4. Stress test and collect scaling evidence

Use two terminals with the deployment profile and region. In the first, start the fixed-rate test.

```bash
python3 scripts/load-test.py load | tee load-results.json
```

This targets the ALB in the local Terraform state, with one request in flight, up to four requests per second and an eight-minute limit. It generates up to roughly 1,920 requests. A slow client or server reduces the achieved rate. The JSON summary contains success and failure counts, successful-request p95 latency, instance IDs and zones. This is a scaling-policy exercise. It does not establish the maximum throughput of the stack.

In the second terminal, repeat these checks approximately once per minute. Record timestamps, target counts and the reason AWS gives for each change.

```bash
export AWS_PROFILE=your-admin-profile
export AWS_REGION=eu-west-2
ASG=$(terraform -chdir=terraform output -raw asg_name)
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,Instances:Instances[*].[InstanceId,LifecycleState]}' --output json
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 8 \
  --query 'Activities[*].[StartTime,StatusCode,Description,Cause]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix sc-lb-alb- \
  --query 'MetricAlarms[*].[AlarmName,StateValue]' --output table
```

When the load phase ends, generate a light trickle while observing scale-in.

```bash
python3 scripts/load-test.py cooldown | tee cooldown-results.json
```

The cooldown sends at most one request every ten seconds for twenty minutes. Look for an increase above two instances during load and a return toward two during recovery. CloudWatch evaluation windows, launch time and warmup affect timing. If a transition takes longer, inspect the scaling activity and alarm history. In CloudWatch, graph ALB `RequestCountPerTarget` with the **Sum** statistic over one minute, alongside ASG `GroupInServiceInstances`. In the Auto Scaling policy view, inspect the AWS-managed target-tracking alarms. The two named monitoring alarms can stay OK during a successful test.

| Phase | Record from your deployment |
| --- | --- |
| Baseline | UTC time, two healthy targets, IDs, zones and private placement |
| Load | UTC time, achieved requests/min, desired and in-service counts, scaling activity and client p95 |
| Recovery | UTC time, scale-in reason, final healthy target count, errors and total successful requests |

## 5. Troubleshoot

| Symptom | Checks |
| --- | --- |
| ALB connection times out | Confirm the client's current public IPv4 /32, region, listener, public routes and ACL return ports. |
| Targets stay unhealthy | Inspect target health reason codes and ASG activity. Confirm the AMI, port 80 security group path, private ACL replies and application readiness check. |
| Scale-out does not occur | Divide successful requests by elapsed minutes and healthy target count. Compare with the target of 60. Check policy alarm state, warmup, max size, launch failures and account quotas. |
| Build stage fails | Review EC2 system log, outbound package access, the local LAMP check and the console readiness marker. |
| No web page after the first apply | The first apply builds the image only. It creates no load balancer, and the AMI build instance powers itself off. Create the AMI as in step 2, then run the Auto Scaling group stage. |
| Browser cannot load the page but curl can | Use `http://` explicitly. The ALB has no HTTPS listener, and browsers that try HTTPS first will time out. |
| A new image fails health checks | Restore the previous known-good AMI ID in tfvars and apply a reviewed plan. Monitor the rolling refresh and target health before retiring the old image. |

### Diagnose without Session Manager

These commands need only your admin profile. Run them from the repository root.

```bash
# Which stage is deployed? An empty alb_dns means only the image build stage exists.
terraform -chdir=terraform output

# Is your current public IPv4 still the client_cidr in terraform.tfvars?
curl -s https://checkip.amazonaws.com
grep client_cidr terraform/terraform.tfvars

# AMI build instance: look for LAMP_AMI_BUILD_READY or LAMP_AMI_BUILD_FAILED and the lines before it.
AMI_BUILD_INSTANCE=$(terraform -chdir=terraform output -raw ami_build_instance_id)
aws ec2 get-console-output --instance-id "$AMI_BUILD_INSTANCE" --latest --output text | grep -nE 'LAMP_AMI_BUILD|Error|error' | tail -20

# Targets: the Reason and Description explain an unhealthy target.
TG=$(terraform -chdir=terraform output -raw target_group_arn)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State,TargetHealth.Reason,TargetHealth.Description]' --output table

# Auto Scaling activity: launch failures and health-check replacements.
ASG=$(terraform -chdir=terraform output -raw asg_name)
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 10 \
  --query 'Activities[*].[StartTime,StatusCode,Description,StatusMessage]' --output table

# Web instance boot log, for a target that never becomes healthy.
aws ec2 get-console-output --instance-id i-xxxxxxxxxxxxxxxxx --latest --output text | tail -60
```

### Optional Session Manager access

Set `enable_ssm = true` in `terraform/terraform.tfvars` and apply. This attaches an instance profile with `AmazonSSMManagedInstanceCore` to the AMI build instance and the launch template. The private web instances have no NAT gateway, so the same setting also creates interface endpoints for `ssm`, `ssmmessages` and `ec2messages`, with the security group and network ACL rules they need. Those endpoints are billed per hour in each zone, so set it back to `false` when you finish debugging. Running instances pick up the profile only after an instance refresh, which the launch template change starts automatically.

## 6. Teardown

First confirm the account and region. Then destroy the Terraform-managed infrastructure.

```bash
aws sts get-caller-identity
terraform -chdir=terraform plan -destroy -out=remove.tfplan
terraform -chdir=terraform apply remove.tfplan
```

### Remove the AMI and its snapshots

`terraform destroy` doesn't remove the AMI. It was created with the AWS CLI, so Terraform doesn't track it, and the AMI and its EBS snapshot keep incurring storage charges until you delete them. First list the project images to confirm what will be removed:

```bash
aws ec2 describe-images --owners self --filters Name=tag:Project,Values=sc-lb \
  --query 'Images[].[ImageId,Name,CreationDate]' --output table
```

Then deregister every AMI tagged `Project=sc-lb` and delete its snapshots. The loop reads each image's snapshot IDs before deregistering it, because they can't be looked up afterwards. Deregistering and deleting can't be undone.

```bash
for AMI in $(aws ec2 describe-images --owners self --filters Name=tag:Project,Values=sc-lb \
    --query 'Images[].ImageId' --output text); do
  SNAPS=$(aws ec2 describe-images --image-ids "$AMI" \
    --query 'Images[].BlockDeviceMappings[].Ebs.SnapshotId' --output text)
  echo "Deregistering $AMI (snapshots: $SNAPS)"
  aws ec2 deregister-image --image-id "$AMI"
  for S in $SNAPS; do
    aws ec2 delete-snapshot --snapshot-id "$S"
  done
done
```

Verify that nothing is left. Both commands should return empty tables.

```bash
aws ec2 describe-images --owners self --filters Name=tag:Project,Values=sc-lb \
  --query 'Images[].ImageId' --output table
aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=sc-lb \
  --query 'Snapshots[].[SnapshotId,State,VolumeSize]' --output table
```

If a snapshot still appears, it may be in use by another AMI or held by a Recycle Bin retention rule. Check it in the EC2 console before deleting it by hand. Keep your Terraform state until the destroy plan succeeds.

## Verification status of the starter

Terraform formatting, dependency installation, shell syntax and rendered EC2 user data were checked during packaging. Run the local Terraform checks in step 2 before applying. Provider-backed validation and mocked plans require a machine that permits Terraform's local plugin socket. Complete the live steps in your own account to obtain evidence of image creation, load balancing, scaling and cost.

## Status checks

Run these from the project root. Set the region and a Terraform output shortcut once:

```bash
export AWS_REGION=$(terraform -chdir=terraform output -raw region)
TF="terraform -chdir=terraform output -raw"
```

### AMI and snapshot

```bash
aws ec2 describe-images --owners self --filters "Name=tag:Project,Values=sc-lb" \
  --query 'Images[].[ImageId,Name,State,CreationDate]' --output table
aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=sc-lb" \
  --query 'Snapshots[].[SnapshotId,State,Progress,VolumeSize]' --output table
```

### AMI build instance (stage 1 only)

```bash
aws ec2 describe-instances --instance-ids "$($TF ami_build_instance_id)" \
  --query 'Reservations[].Instances[].[InstanceId,State.Name,PublicIpAddress]' --output table
aws ec2 get-console-output --instance-id "$($TF ami_build_instance_id)" --latest --output text | grep LAMP_AMI_BUILD
```

### Auto Scaling group (stage 2)

```bash
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$($TF asg_name)" \
  --query 'AutoScalingGroups[].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]' --output table
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$($TF asg_name)" --max-items 5 \
  --query 'Activities[].[StartTime,StatusCode,Description]' --output table
```

### Load balancer and targets (stage 2)

```bash
aws elbv2 describe-load-balancers --names sc-lb-alb \
  --query 'LoadBalancers[].[DNSName,State.Code]' --output table
aws elbv2 describe-target-health --target-group-arn "$($TF target_group_arn)" \
  --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' --output table
curl -s "http://$($TF alb_dns)/index.php"
```

### Alarms (stage 2)

```bash
aws cloudwatch describe-alarms --alarm-name-prefix sc-lb-alb \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

### Everything tagged with the project

```bash
aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=sc-lb \
  --query 'ResourceTagMappingList[].ResourceARN' --output table
```
