# AWS Scaling and Load Balancing

Build a reusable Amazon Machine Image (AMI), distribute HTTP requests across private EC2 instances in two Availability Zones, and observe EC2 Auto Scaling respond to a controlled increase in demand. The web page prints the responding instance ID, Region and Availability Zone.

## Architecture

![Architecture of the AWS scaling and load balancing project](docs/images/architecture.png)

The numbers on the diagram match these steps:

1. Use a temporary Amazon EC2 instance in a public subnet to install Apache, PHP 8.5 and MariaDB 11.4, test the page over localhost and power off.
2. Create a private Amazon Machine Image (AMI) from the stopped instance, and reference it in an EC2 launch template that requires IMDSv2.
3. Restrict HTTP access to the operator's IPv4 /32 with network ACLs and security groups, and route requests through the internet gateway.
4. Use an internet-facing Application Load Balancer to distribute requests to web servers spread across two Availability Zones, with health checks on /index.php.
5. Use an Amazon EC2 Auto Scaling group to run two to four web servers in private subnets. Each page reads its instance ID, Region and Availability Zone from IMDSv2.
6. Use Amazon CloudWatch metrics with a target tracking policy to scale on ALB requests per target, and CloudWatch alarms to flag slow or unhealthy targets.
7. Optionally, use AWS Systems Manager Session Manager with VPC interface endpoints to debug private instances without a NAT gateway.

An [SVG version](docs/architecture.svg) and an editable [draw.io file](docs/architecture.drawio) are in `docs/`. The diagram uses the official AWS Architecture Icons.

| Project objective | Implementation | How to verify |
| --- | --- | --- |
| Create an AMI from EC2 | Terraform launches a temporary Amazon Linux 2023 AMI build instance. Its final steps test the page, write a readiness marker to the EC2 console and shut down. The AWS CLI creates a private AMI. | Confirm the AMI is available and owned by your account. |
| Balance across two zones | An IPv4 Application Load Balancer uses public subnets and forwards HTTP to a target group. | Observe two healthy targets and two distinct instance IDs in page responses. |
| Scale private instances | A launch template uses the custom AMI. The group starts at two instances and caps capacity at four. | Check subnet placement, public IP fields and scaling activities. |
| Monitor performance | CloudWatch alarms cover backend response time and unhealthy targets. Target tracking manages its own scaling alarms. | Compare alarm history, request count per target and in-service capacity over the test window. |
| Stress-test the scaling policy | A bounded HTTP client sends up to four requests per second for eight minutes. | Compare the before, during and recovery observations in the runbook. |
| Explain the cost | Count instance-hours, ALB usage, public IPv4, storage and monitoring. | Reconcile the estimate to billing records for the same period. |

## How the AMI build user data works

The AMI build instance runs [`scripts/ami-build-user-data.sh.tftpl`](scripts/ami-build-user-data.sh.tftpl) once at first boot. Terraform fills in the page from [`web/index.php`](web/index.php) before launch.

1. **Install the LAMP stack.** `dnf` installs Apache, PHP 8.5 with PHP-FPM, and MariaDB 11.4 from the Amazon Linux 2023 repositories. MariaDB is configured with `skip-networking` (see [MariaDB without networking](#mariadb-without-networking)).
2. **Allow the page to reach instance metadata.** The SELinux boolean `httpd_can_network_connect` lets PHP call the metadata endpoint.
3. **Install the page and start the services.** Apache, PHP-FPM and MariaDB are enabled, so they also start on every instance launched from the AMI.
4. **Test before capture.** The script requests the page over localhost and continues only if it returns the instance details. Any failed step writes `LAMP_AMI_BUILD_FAILED` to the EC2 console and leaves the instance running. Only a full success writes `LAMP_AMI_BUILD_READY` and powers the instance off. The runbook captures the image only after [two checks pass](#two-checks-before-capture).
5. **Clean the instance and power off.** `cloud-init clean --logs`, emptying `/etc/machine-id` and deleting the SSH host keys remove everything that identifies the AMI build instance. Each instance launched from the AMI then gets its own machine ID and host keys, and cloud-init runs fresh on it.

### How the page finds its instance ID, Region and zone

On every request, `index.php` calls the EC2 instance metadata service (IMDSv2) at `169.254.169.254`. It first sends a `PUT` to `/latest/api/token` for a short-lived session token. Then it reads `instance-id`, `placement/region` and `placement/availability-zone` with that token. The metadata service is a link-local endpoint on the instance itself, so it needs no IAM role, no credentials and no AWS API call, and it works from private subnets without a NAT gateway. The launch template requires tokens with a hop limit of 1 (see [Require IMDSv2](#require-imdsv2)). If the lookup fails, the page returns HTTP 503 so the load balancer marks the target unhealthy.

## Design decisions

### Scaling on requests per target instead of CPU

The Auto Scaling group uses a target tracking policy on `ALBRequestCountPerTarget` with a target of 60 requests per instance per minute, not on average CPU. The reasons below are each backed by AWS or Microsoft documentation.

- **The target maps directly to per-instance capacity.** For throughput metrics such as ALB request count per target, AWS says the target value represents the optimal average throughput from a single instance for a one-minute period. 60 requests per minute is therefore a statement of how much traffic one web instance should handle. ([AWS: target tracking scaling policies](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html))
- **It meets AWS's rule for a usable target tracking metric.** The metric must increase or decrease in proportion to the number of instances. Requests per target does: twice the instances means half the requests each. ([AWS: target tracking scaling policies](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html))
- **It reacts at one-minute resolution without extra configuration.** AWS recommends scaling on metrics available at one-minute or lower intervals. EC2 metrics such as CPU are published every five minutes unless detailed monitoring is turned on, and this project's launch template doesn't turn it on. ([AWS: target tracking scaling policies](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html))
- **It measures demand, which CPU may not capture.** Microsoft's autoscaling guidance recommends metrics such as requests per second when built-in metrics don't capture the demand that drives scaling. The page here is light (a few metadata lookups), so CPU would likely stay low even while traffic rises. That last point is this project's reasoning, not a documented rule. ([Microsoft: autoscaling best practices](https://learn.microsoft.com/azure/architecture/best-practices/auto-scaling))

**You can combine both metrics.** AWS supports several target tracking policies on one group if each uses a different metric. The group scales out if any policy calls for it and scales in only when all of them agree. Azure autoscale behaves the same way across rules. A CPU policy could be added alongside this one for compute-heavy pages. ([AWS: target tracking scaling policies](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html), [Azure: autoscale best practices](https://learn.microsoft.com/azure/azure-monitor/autoscale/autoscale-best-practices))

**The target of 60 is a teaching value.** It is set low so scaling is visible with the modest load from `scripts/load-test.py`. A production target should come from measured latency and capacity per instance, as described in [docs/architecture.md](docs/architecture.md).

### Prebake a custom AMI

Web instances launch from an AMI that already has Apache, PHP and the page installed, instead of installing them with user data at every launch. AWS says prebaking "can speed up the time to launch and operationalize" an instance, and that bootstrapping large downloads "can slow down deployments and scaling events". The scale-out benefit applies directly here. Any consistency benefit is this project's reasoning, not a quoted claim. ([AWS: prebaking vs. bootstrapping AMIs](https://docs.aws.amazon.com/whitepapers/latest/overview-deployment-options/prebaking-vs.-bootstrapping-amis.html))

### Create the AMI with the AWS CLI

The AMI is created with `aws ec2 create-image` between the two Terraform stages, not as a Terraform resource. This is a project trade-off, not an AWS recommendation: it keeps the build gate visible as runbook steps. The cost is that `terraform destroy` only removes resources Terraform manages, so it leaves the AMI and its snapshot behind. The runbook's teardown has a cleanup loop for them. ([HashiCorp: destroy infrastructure](https://developer.hashicorp.com/terraform/tutorials/docker-get-started/docker-destroy))

### Two checks before capture

The runbook creates the image only when the instance is `stopped` **and** the console log shows `LAMP_AMI_BUILD_READY`. The stopped state alone can't tell a clean finish from a failure. AWS describes console output as buffered and posted around state transitions, and says it "is not continuously updated". So the script waits for the stop first, then retries the console log until the marker appears. ([AWS: instance console output](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/instance-console.html))

### Latest AL2023 from the SSM public parameter

The AMI build instance reads its source image from `/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64` instead of a hard-coded AMI ID. AWS says these public parameters ensure "you're using the latest AMIs", and that each one always points to the latest version in a given Region, so the same code works in any Region. ([AWS: find the latest AMI with Parameter Store](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/finding-an-ami-parameter-store.html))

### Require IMDSv2

The launch template sets `http_tokens = "required"` and a response hop limit of 1. AWS recommends enforcing IMDSv2 on all new instances. Its session tokens need a `PUT` first, which AWS says protects against open WAFs, reverse proxies and the vast majority of SSRF vulnerabilities. A hop limit of 1 stops the token leaving the instance. Apache runs on the instance itself, so the page still works. The step-by-step lookup is in [How the page finds its instance ID, Region and zone](#how-the-page-finds-its-instance-id-region-and-zone). ([AWS: transition to IMDSv2](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/instance-metadata-transition-to-version-2.html), [AWS Security Blog: IMDSv2 defense in depth](https://aws.amazon.com/blogs/security/defense-in-depth-open-firewalls-reverse-proxies-ssrf-vulnerabilities-ec2-instance-metadata-service/))

### Private instances without NAT

Web instances run in private subnets with no NAT gateway, and are reached only through the ALB. They don't need outbound internet because everything is baked into the AMI. Leaving NAT out also cuts cost (see [docs/finops.md](docs/finops.md)); that is this project's reasoning. For debugging, `enable_ssm = true` adds Session Manager through VPC interface endpoints for `ssm`, `ssmmessages` and `ec2messages`. AWS says that with PrivateLink you don't need an internet gateway or NAT device, and traffic between the instances and Systems Manager stays on the Amazon network. ([AWS: Systems Manager VPC endpoints](https://docs.aws.amazon.com/systems-manager/latest/userguide/setup-create-vpc.html))

<details>
<summary>Evidence: web instances have no public IP</summary>

```bash
aws ec2 describe-instances --filters "Name=tag:aws:autoscaling:groupName,Values=$ASG" \
  'Name=instance-state-name,Values=running' \
  --query 'Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone,SubnetId,PublicIpAddress]' --output table
```

![Both web instances in private subnets with no public IP address](docs/images/03b-web-instances-private-no-public-ip.png)

</details>

### MariaDB without networking

MariaDB runs with `skip-networking`. MariaDB documents that with this setting the server "will not listen for TCP/IP connections at all", so only local clients over the Unix socket can connect. The page doesn't use a database, so nothing needs network access. Keeping MariaDB installed but closed makes the image a complete LAMP base without an open database port; that choice is this project's reasoning. ([MariaDB: remote client access](https://mariadb.com/docs/server/mariadb-quickstart-guides/mariadb-remote-connection-guide))

## Results

Screenshots from a live deployment in eu-west-2, in the order the [runbook](docs/runbook.md) produces them. Expand **Commands** under each image to see the Terraform and AWS CLI commands that produced or verified it, and the Terraform resource behind it. The account ID, public IP address, ARNs and profile names are fully hidden. Instance, AMI, snapshot, VPC and network ACL IDs keep their first few characters so you can tell them apart. The load balancer DNS name keeps its prefix only.

**1. The AMI is private and available.** The AMI build passed both checks and the AWS CLI created a private image owned by the account. ([Runbook step 2](docs/runbook.md#create-the-ami))

![Private AMI in the Available state](docs/images/01-ami-available.png)

<details>
<summary>Commands: Stage 1: build, gate and capture the AMI</summary>

Defined in [`aws_instance.ami_build`](terraform/ami-build.tf), with the image ID from the [SSM public parameter](terraform/ami-build.tf).

```bash
terraform -chdir=terraform plan -out=build.tfplan
terraform -chdir=terraform apply build.tfplan

ID=$(terraform -chdir=terraform output -raw ami_build_instance_id)
aws ec2 wait instance-stopped --instance-ids "$ID"                                 # gate 1
aws ec2 get-console-output --instance-id "$ID" --output text | grep LAMP_AMI_BUILD  # gate 2: READY

TAGS='Tags=[{Key=Project,Value=sc-lb},{Key=Environment,Value=demo}]'
AMI_ID=$(aws ec2 create-image --instance-id "$ID" --name "sc-lb-lamp-ami-$ID" \
  --tag-specifications "ResourceType=image,$TAGS" "ResourceType=snapshot,$TAGS" \
  --query ImageId --output text)
aws ec2 wait image-available --image-ids "$AMI_ID"
aws ec2 describe-images --owners self --image-ids "$AMI_ID" \
  --query 'Images[0].{Image:ImageId,State:State,Public:Public,Name:Name}' --output table
```

Output:

![Stage 1 saved plan and apply: 23 resources added](docs/images/01a-terraform-stage1-plan-apply.png)

</details>

**2. HTTP is open only to one address.** The public network ACL allows port 80 from a single /32, which is the `client_cidr` in `terraform.tfvars`. Return traffic uses the ephemeral port rule. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Public network ACL inbound rules with HTTP restricted to a /32](docs/images/02-public-nacl-inbound-32.png)

<details>
<summary>Commands: Stage 2: deploy, then check the network ACL</summary>

Defined in [`aws_network_acl.public`](terraform/security.tf), rule 100 uses `var.client_cidr`.

```bash
# Point stage 2 at the new AMI, then plan and apply.
sed -i.bak -e 's/^create_ami_build_instance *=.*/create_ami_build_instance = false/' \
  -e "s/^web_ami_id *=.*/web_ami_id = \"$AMI_ID\"/" terraform/terraform.tfvars
terraform -chdir=terraform plan -out=asg-alb.tfplan
terraform -chdir=terraform apply asg-alb.tfplan

aws ec2 describe-network-acls --filters Name=tag:Name,Values=sc-lb-public-nacl \
  --query 'NetworkAcls[].Entries[?Egress==`false`].[RuleNumber,PortRange.From,PortRange.To,CidrBlock,RuleAction]' \
  --output table
```

Output:

![Stage 2 apply of the saved plan: 8 added, 4 destroyed, with outputs](docs/images/02a-terraform-stage2-apply.png)

</details>

**3. Healthy targets in both Availability Zones.** The ALB target group reports two healthy instances, one in eu-west-2a and one in eu-west-2b. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Target group with two healthy targets in two zones](docs/images/03-target-group-healthy-both-azs.png)

<details>
<summary>Commands: Check target health</summary>

Defined in [`aws_lb_target_group.web`](terraform/asg-alb.tf) and [`aws_autoscaling_group.web`](terraform/asg-alb.tf).

```bash
TG=$(terraform -chdir=terraform output -raw target_group_arn)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State]' --output table
```

Output:

![describe-target-health showing two healthy targets](docs/images/03a-target-health-cli.png)

</details>

**4. Requests spread across instances.** Refreshing the page through the ALB alternates between the two instances and zones. Each page reads its own details from IMDSv2. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Web page alternating between instances in eu-west-2a and eu-west-2b](docs/images/04-page-different-instance-ids.gif)

<details>
<summary>Commands: Request the page through the ALB</summary>

Defined in [`web/index.php`](web/index.php), baked into the AMI by the [user data](scripts/ami-build-user-data.sh.tftpl).

```bash
ALB=$(terraform -chdir=terraform output -raw alb_dns)
for n in {1..12}; do curl --fail --max-time 5 --silent --show-error "http://$ALB/index.php"; done
```

Output:

![curl loop responses alternating between two instances and zones](docs/images/04a-curl-loop-cli.png)

</details>

**5. Load test results.** 1,875 requests over eight minutes, none failed, p95 of 88 ms. The two instances added during scale-out started serving traffic before the test ended. ([Runbook step 4](docs/runbook.md#4-stress-test-and-collect-scaling-evidence))

![Load test JSON results showing requests per instance and zone](docs/images/05-load-test-results.png)

<details>
<summary>Commands: Run the load test in tmux</summary>

Defined in [`scripts/load-test.py`](scripts/load-test.py), which reads the ALB from Terraform state.

```bash
tmux new -s loadtest
python3 scripts/load-test.py load | tee load-results.json
# Detach with Ctrl+B, then d. Reattach with: tmux attach -t loadtest
```

</details>

**6. The scale-out alarm fires.** Requests per target rose above the target of 60 for three minutes, so the target tracking `AlarmHigh` alarm went into `In alarm`. ([Runbook step 4](docs/runbook.md#watch-scaling-from-your-normal-shell))

![Target tracking AlarmHigh alarm graph crossing the threshold of 60](docs/images/06-cloudwatch-alarm-high-firing.png)

<details>
<summary>Commands: Check the target tracking alarms</summary>

Defined in [`aws_autoscaling_policy.request_count_target_tracking`](terraform/asg-alb.tf), `ALBRequestCountPerTarget` with `target_value = 60`. AWS creates the `AlarmHigh` and `AlarmLow` alarms from this policy..

```bash
ASG=$(terraform -chdir=terraform output -raw asg_name)
aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

</details>

**7. The Auto Scaling group scales out from two to four.** The scaling activity history shows the alarm triggering the policy and two new instances launching. ([Runbook step 4](docs/runbook.md#watch-scaling-from-your-normal-shell))

![Auto Scaling activity history showing desired capacity changing from 2 to 4](docs/images/07-asg-scale-out-activity.png)

<details>
<summary>Commands: Check scaling activity</summary>

Defined in [`aws_autoscaling_group.web`](terraform/asg-alb.tf), `min_size = 2`, `max_size = 4`.

```bash
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 8 \
  --query 'Activities[*].[StartTime,StatusCode,Description,Cause]' --output table
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,Instances:Instances[*].[InstanceId,LifecycleState]}' \
  --output json
```

Output:

![Auto Scaling group at desired 4 with four InService instances](docs/images/07a-asg-at-four-instances-cli.png)

</details>

**8. It scales back in after the cooldown.** With traffic near zero for 15 minutes, `AlarmLow` fires and the group returns to two instances. ([Runbook step 4](docs/runbook.md#cooldown))

![AlarmLow in ALARM and the group back at two instances](docs/images/08-scale-in-after-cooldown.png)

<details>
<summary>Commands: Run the cooldown and check scale-in</summary>

Defined in the same target tracking policy, which scales in through its `AlarmLow` alarm.

```bash
python3 scripts/load-test.py cooldown | tee cooldown-results.json   # inside tmux

aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,Instances:Instances[*].[InstanceId,LifecycleState]}' \
  --output json
```

</details>

**9. Teardown leaves nothing behind.** `terraform destroy` removed all 27 resources, then the cleanup loop deregistered the AMI and deleted its snapshot. ([Runbook step 6](docs/runbook.md#6-teardown))

![Terraform destroy output and the AMI cleanup loop](docs/images/09-teardown-and-ami-cleanup.png)

<details>
<summary>Commands: Destroy, then remove the AMI</summary>

Defined in everything in [`terraform/`](terraform/). The AMI is outside Terraform, so the loop removes it (see [Create the AMI with the AWS CLI](#create-the-ami-with-the-aws-cli))..

```bash
aws sts get-caller-identity
terraform -chdir=terraform plan -destroy -out=remove.tfplan
terraform -chdir=terraform apply remove.tfplan

for AMI in $(aws ec2 describe-images --owners self --filters Name=tag:Project,Values=sc-lb \
    --query 'Images[].ImageId' --output text); do
  SNAPS=$(aws ec2 describe-images --image-ids "$AMI" \
    --query 'Images[].BlockDeviceMappings[].Ebs.SnapshotId' --output text)
  echo "Deregistering $AMI (snapshots: $SNAPS)"
  aws ec2 deregister-image --image-id "$AMI"
  for S in $SNAPS; do aws ec2 delete-snapshot --snapshot-id "$S"; done
done
```

</details>

## Start here

1. Read the [design and naming conventions](docs/architecture.md).
2. Follow the [runbook](docs/runbook.md) to select your existing admin role profile, build the image and deploy the load balancer and Auto Scaling group.
3. Run the load test and record your observations before teardown.
   Tear down with the [runbook](docs/runbook.md#6-teardown). `terraform destroy` doesn't remove the AMI or its snapshot, so the runbook includes a loop that deregisters every AMI tagged `Project=sc-lb` and deletes its snapshots.
4. Complete the [FinOps worksheet](docs/finops.md).

Terraform source is in `terraform/`. The image build and test client are in `scripts/`. Run the Terraform formatting check, validation and mocked tests locally by following step 2 of the runbook. Live measurements belong to the AWS account and time window in which the project is deployed.
