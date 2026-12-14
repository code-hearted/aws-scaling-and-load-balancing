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

Run every Terraform command from the repository root. `-chdir=terraform` makes Terraform work in the `terraform/` folder, so file paths such as the plan file are relative to `terraform/`.

```bash
# Download the AWS provider at the exact versions and hashes pinned in .terraform.lock.hcl.
terraform -chdir=terraform init -lockfile=readonly

# Check formatting in terraform/ and its subfolders. Reports files to fix and changes nothing.
terraform -chdir=terraform fmt -check -recursive

# Check syntax, references and argument types without contacting AWS.
terraform -chdir=terraform validate

# Run the mocked tests. Terraform finds every *.tftest.hcl file in terraform/ and terraform/tests/.
# To run one file only: terraform -chdir=terraform test -filter=tests/stages.tftest.hcl
terraform -chdir=terraform test

# Preview the changes for the AMI build stage and save them to terraform/build.tfplan.
terraform -chdir=terraform plan -out=build.tfplan

# Apply exactly the saved plan, with no new prompt and no re-planning.
terraform -chdir=terraform apply build.tfplan
```

Saved plans are gitignored (`*.tfplan`) because they can contain resource details from your account. The same `plan -out` then `apply` pattern is used for the Auto Scaling group stage (`asg-alb.tfplan`) and for teardown (`remove.tfplan`).

### Create the AMI

The AMI build instance installs the stack, tests the page and powers itself off. It powers off only after every step has passed. If any step fails, the user data stops and the instance stays running. Before you create the image, two checks must pass: the instance has stopped, and the console log shows the success marker. This takes a few minutes.

**Check 1: wait for the instance to stop.**

```bash
export AWS_REGION=$(terraform -chdir=terraform output -raw region)
ID=$(terraform -chdir=terraform output -raw ami_build_instance_id)
aws ec2 wait instance-stopped --instance-ids "$ID"
```

The waiter gives up after 10 minutes. If it times out, run it once more. If the instance is still `running` after about 20 minutes, the build most likely failed. Go to check 2 to find the failing line.

**Check 2: confirm the success marker in the console log.**

```bash
aws ec2 get-console-output --instance-id "$ID" --output text | grep LAMP_AMI_BUILD
```

- `LAMP_AMI_BUILD_READY` means the build passed. Continue to create the AMI.
- `LAMP_AMI_BUILD_FAILED at line N` names the failing line of `scripts/ami-build-user-data.sh.tftpl`. Don't create an image. Fix the line and rebuild with `-replace` as described below.
- No output means the log hasn't caught up yet. The console log is accurate but can lag several minutes behind the shutdown. Wait a minute and run the command again. Don't create the image until `READY` appears.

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

Confirm `available` and `Public=False`. `scripts/create-ami.sh` runs these same steps in one go if you prefer a single command. It applies both checks, retries the console log for up to 10 minutes, and stops without creating an image if it finds `FAILED` or no marker. After fixing the cause, use a reviewed replacement plan with `-replace='aws_instance.ami_build[0]'` to rebuild. The AMI build instance has no inbound access.

Evidence: [Results 1, the private AMI](../README.md#results).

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
terraform -chdir=terraform output -raw dashboard_url   # CloudWatch dashboard link for step 4
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State]' --output table
aws ec2 describe-instances --filters "Name=tag:aws:autoscaling:groupName,Values=$ASG" \
  'Name=instance-state-name,Values=running' \
  --query 'Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone,SubnetId,PublicIpAddress]' --output table
for n in {1..12}; do curl --fail --max-time 5 --silent --show-error "http://$ALB/index.php"; done
```

Expect two healthy targets in different zones, blank public IP fields, and responses showing the instance ID, Region and zone. A short response sample need not alternate in a fixed order.

Evidence: [Results 2 to 4](../README.md#results), the /32 network ACL rule, healthy targets in both zones and the page alternating between instances.

## 4. Stress test and collect scaling evidence

Run the load test inside a tmux session, detach from it, and run the scaling checks in your normal shell. The test keeps running while you're detached.

### Start the load test in tmux

Export the profile and region first, from the project root, so the tmux session inherits them. Then start a session and run the test inside it.

```bash
export AWS_PROFILE=your-admin-profile
export AWS_REGION=eu-west-2
tmux new -s loadtest
python3 scripts/load-test.py load | tee load-results.json
```

Detach with `Ctrl+B`, then `d`: press `Ctrl+B`, release both keys, then press `d`. You're back in your normal shell and the test keeps running.

This targets the ALB in the local Terraform state, with one request in flight, up to four requests per second and an eight-minute limit. It generates up to roughly 1,920 requests. A slow client or server reduces the achieved rate. The JSON summary contains success and failure counts, successful-request p95 latency, instance IDs and zones. This is a scaling-policy exercise. It does not establish the maximum throughput of the stack.

| Action | Command |
| --- | --- |
| Check the session is still running | `tmux ls` |
| View the test's progress | `tmux attach -t loadtest` |
| Leave it running again | `Ctrl+B`, then `d` |
| Close the session after the test finishes | `exit` (inside the session) |

- Don't type `exit` inside the session while the test is running. It ends the test.
- You can't type `tmux detach` while the test is running in the foreground. Use `Ctrl+B`, then `d`.
- On Windows Terminal, if `Ctrl+B` does nothing, the terminal may be capturing it. Remove that binding under **Settings > Actions**.

Alternatively, start the test detached in one line. The `read` keeps the session open after the test so you can see the summary.

```bash
tmux new -d -s loadtest 'python3 scripts/load-test.py load | tee load-results.json; read'
```

### Watch scaling from your normal shell

While detached, run these checks about once a minute. Record timestamps, target counts and the reason AWS gives for each change.

```bash
ASG=$(terraform -chdir=terraform output -raw asg_name)
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,Instances:Instances[*].[InstanceId,LifecycleState]}' --output json
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 8 \
  --query 'Activities[*].[StartTime,StatusCode,Description,Cause]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix sc-lb-alb- \
  --query 'MetricAlarms[*].[AlarmName,StateValue]' --output table
```

To refresh automatically instead, wrap a check in `watch`. Press `Ctrl+C` to stop it.

```bash
watch -n 60 "aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $ASG \
  --query 'AutoScalingGroups[0].Instances[*].[InstanceId,AvailabilityZone,LifecycleState]' --output table"
```

To see the same history in the console, open **EC2 > Auto Scaling groups**, select the `sc-lb-web-asg-…` group and open the **Activity** tab. **Activity history** lists each launch and termination with its status and cause. The **Instance management** tab shows the instances and their lifecycle state, and **EC2 > Instances** shows the new ones as "Initializing" until their status checks pass.

Keep the CloudWatch dashboard (`sc-lb-dashboard`) open while the test runs. Requests per target should cross the 60 line and capacity should step from 2 to 4. Take a screenshot once both are visible and save it as `docs/images/10-cloudwatch-dashboard.png`. What each widget shows is in [monitoring.md](monitoring.md).

Evidence: [Results 5 to 7](../README.md#results), the load test output, the `AlarmHigh` graph and the scale-out activity.

### Cooldown

When the load test has finished, attach with `tmux attach -t loadtest` and run the cooldown in the same session. Then detach again and keep watching scale-in from your normal shell.

```bash
python3 scripts/load-test.py cooldown | tee cooldown-results.json
```

When the cooldown finishes, type `exit` in the session to close it.

The cooldown sends at most one request every ten seconds for twenty minutes. Look for an increase above two instances during load and a return toward two during recovery. CloudWatch evaluation windows, launch time and warmup affect timing. If a transition takes longer, inspect the scaling activity and alarm history. The dashboard shows ALB `RequestCountPerTarget` (**Sum** over one minute) alongside ASG `GroupInServiceInstances`. In the Auto Scaling policy view, inspect the AWS-managed target-tracking alarms. The two named monitoring alarms can stay OK during a successful test.

| Phase | Record from your deployment |
| --- | --- |
| Baseline | UTC time, two healthy targets, IDs, zones and private placement |
| Load | UTC time, achieved requests/min, desired and in-service counts, scaling activity and client p95 |
| Recovery | UTC time, scale-in reason, final healthy target count, errors and total successful requests |

Evidence: [Results 8](../README.md#results), `AlarmLow` firing and the group back at two instances.

## 5. Troubleshoot

| Symptom | Checks |
| --- | --- |
| ALB connection times out | Confirm the client's current public IPv4 /32, region, listener, public routes and ACL return ports. |
| Targets stay unhealthy | Inspect target health reason codes and ASG activity. Confirm the AMI, port 80 security group path, private ACL replies and application readiness check. |
| Scale-out does not occur | Divide successful requests by elapsed minutes and healthy target count. Compare with the target of 60. Check policy alarm state, warmup, max size, launch failures and account quotas. |
| Build stage fails (instance stays running) | Grep the console log for `LAMP_AMI_BUILD_FAILED` to find the failing line. Check outbound package access and the local LAMP check. |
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

Not used in the documented run, which needed no shell access. The setting is in the code and covered by a mocked test, but it hasn't been tested live. Set `enable_ssm = true` in `terraform/terraform.tfvars` and apply. This attaches an instance profile with `AmazonSSMManagedInstanceCore` to the AMI build instance and the launch template. The private web instances have no NAT gateway, so the same setting also creates interface endpoints for `ssm`, `ssmmessages` and `ec2messages`, with the security group and network ACL rules they need. Those endpoints are billed per hour in each zone, so set it back to `false` when you finish debugging. Running instances pick up the profile only after an instance refresh, which the launch template change starts automatically.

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

Verify that nothing is left. All three commands should return empty results.

```bash
aws ec2 describe-images --owners self --filters Name=tag:Project,Values=sc-lb \
  --query 'Images[].ImageId' --output table
aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=sc-lb \
  --query 'Snapshots[].[SnapshotId,State,VolumeSize]' --output table
aws cloudwatch list-dashboards --dashboard-name-prefix sc-lb \
  --query 'DashboardEntries[].DashboardName' --output table
```

If a snapshot still appears, it may be in use by another AMI or held by a Recycle Bin retention rule. Check it in the EC2 console before deleting it by hand. Keep your Terraform state until the destroy plan succeeds.

Evidence: [Results 9](../README.md#results), the destroy output and the AMI cleanup.

The next day, check the actual spend in Cost Explorer as described in [cost-analysis.md](cost-analysis.md).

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

### Check each resource is live (stage 2)

Run these after the Auto Scaling group stage apply, from the project root, with `AWS_REGION` and `TF` set as above. Each comment gives the expected result.

```bash
# Load balancer: expect State "active" and Scheme "internet-facing".
aws elbv2 describe-load-balancers --load-balancer-arns "$($TF alb_arn)" \
  --query 'LoadBalancers[].[LoadBalancerName,State.Code,Scheme,DNSName]' --output table

# Public network ACL: expect rule 100 allowing port 80 from your client_cidr /32 only, and a final deny.
aws ec2 describe-network-acls --filters Name=tag:Name,Values=sc-lb-public-nacl \
  --query 'NetworkAcls[].Entries[?Egress==`false`].[RuleNumber,PortRange.From,PortRange.To,CidrBlock,RuleAction]' \
  --output table

# Target group: expect two targets, both "healthy". A new instance shows "initial" for about a minute.
aws elbv2 describe-target-health --target-group-arn "$($TF target_group_arn)" \
  --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' --output table

# Auto Scaling group: expect at least two instances, "InService" and "Healthy", in two different zones.
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$($TF asg_name)" \
  --query 'AutoScalingGroups[].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]' --output table

# Launch template: expect the ID to match the launch_template_id output, and the version to be the latest.
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$($TF asg_name)" \
  --query 'AutoScalingGroups[].[LaunchTemplate.LaunchTemplateId,LaunchTemplate.Version]' --output table
$TF launch_template_id; echo

# Recent scaling activity: expect "Successful" launches, with a cause from the target tracking policy during load.
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$($TF asg_name)" --max-items 5 \
  --query 'Activities[].[StartTime,StatusCode,Description]' --output table

# Alarms: expect sc-lb-alb-slow-targets and sc-lb-alb-unhealthy-targets, both "OK" when idle.
# The TargetTracking-* alarms belong to the scaling policy. One of them is normally "ALARM" when idle (scale-in side).
aws cloudwatch describe-alarms --alarm-name-prefix sc-lb-alb- \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$($TF asg_name)" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table

# End to end: expect HTTP 200 each time, and the Instance and AZ lines to change between responses.
ALB=$($TF alb_dns)
for n in {1..8}; do curl -s --max-time 5 "http://$ALB/index.php" | grep -E '^(Instance|AZ):' | paste -sd ' '; done
```

### Everything tagged with the project

```bash
aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=sc-lb \
  --query 'ResourceTagMappingList[].ResourceARN' --output table
```
