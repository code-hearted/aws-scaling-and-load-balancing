# AWS Scaling and Load Balancing

Highly available web tier on AWS, built with Terraform and the AWS CLI. Bake a custom AMI, run it across two Availability Zones behind an Application Load Balancer, and watch EC2 Auto Scaling react to real traffic. Every page shows which instance, Region and zone answered.

**Objective:** Run a private, self-healing web tier that scales on demand, built as Infrastructure as Code (IaC).

**Technologies**

- Terraform (AWS provider 6.x, saved plans, mocked `terraform test`)
- AWS CLI
- Amazon EC2, custom AMI, launch template, Amazon Linux 2023
- Application Load Balancer (ALB), target group, health checks
- EC2 Auto Scaling group, target tracking on `ALBRequestCountPerTarget`
- Amazon CloudWatch metrics and alarms
- Amazon VPC, public and private subnets, network ACLs (NACLs), security groups
- IMDSv2
- Apache, PHP 8.5, MariaDB 11.4 (LAMP)

**What I built**

- A custom AMI with the web stack preinstalled, captured only after the build passes its tests.
- An internet-facing ALB, restricted to my IPv4 /32 for testing.
- Two to four private web servers across two AZs, with no public IPs or NAT gateway.
- Target tracking scaling at 60 requests per target per minute.
- CloudWatch alarms for slow and unhealthy targets.

**Skills demonstrated**

- IaC with a two-stage Terraform workflow (`plan -out`, then `apply` the saved plan)
- High availability and load balancing across AZs
- Choosing a scaling metric (requests per target, not CPU) and justifying it from AWS documentation
- Layered network security: NACLs, security groups, private subnets
- Reducing exposure: IMDSv2 required with hop limit 1, and MariaDB not listening on port 3306
- Load testing, CloudWatch monitoring and alarms, and clean teardown

**Portfolio demonstration:** A live, documented run from AMI build to scale-out and teardown, with redacted evidence and the exact commands for each step.

## Architecture

![Architecture of the AWS scaling and load balancing project](docs/images/architecture.png)

The numbers on the diagram match these steps:

1. A temporary EC2 instance in a public subnet installs Apache, PHP 8.5 and MariaDB 11.4, tests the page over localhost and powers off.
2. The AWS CLI creates a private AMI from the stopped instance. An EC2 launch template uses it and requires IMDSv2.
3. Network ACLs and security groups restrict HTTP to a single test IPv4 /32 (the `client_cidr` in `terraform.tfvars`). Requests come in through the internet gateway.
4. An internet-facing Application Load Balancer spreads requests across two Availability Zones, with health checks on `/index.php`.
5. An EC2 Auto Scaling group runs two to four web servers in private subnets, balanced evenly across both zones: one per zone at two instances, two per zone at four. Each page reads its instance ID, Region and zone from IMDSv2.
6. CloudWatch drives a target tracking policy on ALB requests per target. CloudWatch alarms flag slow or unhealthy targets.

> [!NOTE]
> **Not shown:** an optional `enable_ssm` setting adds Session Manager through VPC interface endpoints, for debugging private instances without a NAT gateway. It's in the code and covered by a mocked Terraform test, but wasn't deployed in this run.

An [SVG version](docs/images/architecture.svg) and an editable [draw.io file](docs/images/architecture.drawio) are in `docs/images/`. The diagram uses the official AWS Architecture Icons.

| Objective | How it's built | How to verify |
| --- | --- | --- |
| Create an AMI from EC2 | Terraform launches a temporary Amazon Linux 2023 instance. It tests the page, prints `LAMP_AMI_BUILD_READY` to the EC2 system log if the build passed, and shuts down. The AWS CLI creates a private AMI. | AMI is `available` and owned by your account. |
| Balance across two AZs | An IPv4 ALB in public subnets forwards HTTP to a target group. | Two healthy targets, two different instance IDs in responses. |
| Scale private instances | Launch template with the custom AMI. The group starts at two and caps at four. | Instances sit in private subnets with no public IP, and the scaling activity history shows launches. |
| Monitor performance | CloudWatch alarms on response time (`sc-lb-alb-slow-targets`) and unhealthy targets (`sc-lb-alb-unhealthy-targets`). Target tracking creates its own `AlarmHigh` (scale out) and `AlarmLow` (scale in) alarms. | Alarm history, request count per target and in-service capacity over the test. |
| Stress-test scaling | `scripts/load-test.py` sends web requests to the ALB, up to four a second, for eight minutes. | Before, during and recovery observations in the runbook. |
| Explain the cost | Instance-hours, ALB usage, public IPv4, storage and monitoring, worked through in [cost analysis (FinOps)](docs/cost-analysis.md). | In Cost Explorer, filter by the `Project=sc-lb` tag and the test dates, and compare the result with the estimate. Activate the tag as a cost allocation tag first. |

## How the AMI build works

The build instance runs [`scripts/ami-build-user-data.sh.tftpl`](scripts/ami-build-user-data.sh.tftpl) once at first boot. Terraform injects the page from [`web/index.php`](web/index.php) before launch.

1. **Install the LAMP stack.** `dnf` installs Apache, PHP 8.5 with PHP-FPM, and MariaDB 11.4 from the Amazon Linux 2023 repos. MariaDB runs with `skip-networking` (see [MariaDB without networking](#mariadb-without-networking)).
2. **Allow metadata calls.** The SELinux boolean `httpd_can_network_connect` lets PHP reach the metadata endpoint.
3. **Install the page and enable services.** Apache, PHP-FPM and MariaDB start on every instance launched from the AMI.
4. **Test before capture.** The script requests the page over localhost. The markers go to the EC2 system log (console output), which you read with `aws ec2 get-console-output` or **Actions > Monitor and troubleshoot > Get system log** in the console. They aren't written to a file on the instance. A failure prints `LAMP_AMI_BUILD_FAILED at line N` and leaves the instance running. Success prints `LAMP_AMI_BUILD_READY` and powers off. The image is captured only after [two checks pass](#two-checks-before-capture).
5. **Clean up and power off.** cloud-init is the tool that runs first-boot setup on EC2, including user data, SSH host keys and the hostname. It records that it has run, so it skips that setup on later boots. `cloud-init clean --logs` clears that record and its logs. Emptying `/etc/machine-id` and deleting the SSH host keys remove the rest of the build instance's identity. Each new instance gets its own machine ID and host keys, and cloud-init runs fresh. Finally, `systemctl poweroff --no-block` shuts the OS down, and because `instance_initiated_shutdown_behavior = "stop"`, AWS stops the instance rather than terminating it.

### How the page finds its instance ID, Region and zone

On each request, `index.php` calls the instance metadata service (IMDSv2) at `169.254.169.254`. It sends a `PUT` to `/latest/api/token` for a short-lived token, then reads `instance-id`, `placement/region` and `placement/availability-zone` with it. The endpoint is link-local, so there's no IAM role, no credentials and no AWS API call, and it works from private subnets without NAT. The launch template requires tokens with a hop limit of 1 (see [Require IMDSv2](#require-imdsv2)). If the lookup fails, the page returns HTTP 503 and the ALB marks the target unhealthy.

## Design decisions

### Scale on requests per target, not CPU

Target tracking on `ALBRequestCountPerTarget`, with a target of 60 requests per instance per minute.

- **Maps to capacity.** 60 is how much traffic one web server should handle each minute.
- **Scales in proportion.** Twice the instances means half the requests each, which is what target tracking needs.
- **One-minute data.** ALB metrics arrive every minute. EC2 CPU arrives every five minutes without detailed monitoring, which isn't enabled here.
- **Measures demand.** The page is light, so real traffic barely moves CPU. CPU only climbs under a synthetic CPU stress test (such as `stress-ng`), which tests the server rather than user demand.

**Both can work together.** A group can have several target tracking policies on different metrics. It scales out if any asks and scales in only when all agree, so a CPU policy can be added for compute-heavy pages.

> [!NOTE]
> **60 is set low for the demo**, so the load test can trigger scaling. In production, set it from load testing ([docs/architecture.md](docs/architecture.md)).

### Prebake a custom AMI

Web instances launch with Apache, PHP and the page already installed, instead of installing them at every launch. New instances start faster, so scale-out is quicker, and every instance runs the same tested build.

### Create the AMI with the AWS CLI

`aws ec2 create-image` runs between the two Terraform stages, not as a Terraform resource. This keeps the build checks visible in the runbook. The trade-off is that `terraform destroy` leaves the AMI and its snapshot behind, so after the destroy you run a `for` loop that deregisters the AMI and deletes its snapshot ([runbook step 6](docs/runbook.md#remove-the-ami-and-its-snapshots)).

### Two checks before capture

The image is captured only when the instance is `stopped` **and** the system log shows `LAMP_AMI_BUILD_READY`. A stopped instance alone doesn't prove the build passed. The system log can lag behind the shutdown, so you wait for the stop with `aws ec2 wait instance-stopped`, then check the log again until the marker appears. [`scripts/create-ami.sh`](scripts/create-ami.sh) does both automatically, retrying the log every 15 seconds for up to 10 minutes.

### Latest AL2023 from the SSM public parameter

The build instance reads its base image from `/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64`, not a hard-coded AMI ID. It always gets the latest Amazon Linux 2023 image, and the same code works in any Region.

### Require IMDSv2

The launch template sets `http_tokens = "required"` and a response hop limit of 1. IMDSv2 needs a session token from a `PUT` request first, which blocks most SSRF and open-proxy attacks on instance metadata. Hop limit 1 keeps the token on the instance. Apache runs on the instance itself, so the page still works.

### Private instances without NAT

Web servers sit in private subnets with no NAT gateway, reachable only through the ALB. Everything they need is baked into the AMI, so they need no outbound internet, and dropping NAT cuts cost (see [cost analysis (FinOps)](docs/cost-analysis.md)). This run needed no shell access. For future debugging, an optional `enable_ssm = true` setting adds Session Manager through VPC interface endpoints, with no NAT needed. It wasn't enabled in this run.

### MariaDB without networking

MariaDB runs with `skip-networking`, so it doesn't listen on port 3306 and only local clients on the Unix socket can connect. The page uses no database, so nothing needs network access. The image stays a complete LAMP base without an open database port.

## Results

Results from a live run in eu-west-2, in runbook order. Each **Commands** dropdown shows the Terraform and AWS CLI commands that produced the result, the Terraform resource behind it, and the terminal output.

### 1. Private AMI built and captured

The AMI build passed both checks, and the AWS CLI created a private image owned by the account. ([Runbook step 2](docs/runbook.md#create-the-ami))

![Private AMI in the Available state](docs/images/01-ami-available.png)

<details>
<summary>Commands: stage 1 build and AMI capture</summary>

Defined in [`aws_instance.ami_build`](terraform/ami-build.tf#L5), which ran [`scripts/ami-build-user-data.sh.tftpl`](scripts/ami-build-user-data.sh.tftpl) at first boot. Its base image came from the [SSM public parameter](terraform/ami-build.tf#L1).

Stage 1 settings used in `terraform/terraform.tfvars`:

![terraform.tfvars for stage 1 with create_ami_build_instance = true](docs/images/01a-terraform-tfvars-stage1.png)

```bash
terraform -chdir=terraform plan -out=build.tfplan
terraform -chdir=terraform apply build.tfplan
```

Output:

![Stage 1 saved plan and apply: 23 resources added](docs/images/01b-terraform-stage1-plan-apply.png)

Then the build was checked and the AMI captured:

```bash
ID=$(terraform -chdir=terraform output -raw ami_build_instance_id)
aws ec2 wait instance-stopped --instance-ids "$ID"                                 # gate 1: waits for the script's poweroff
aws ec2 get-console-output --instance-id "$ID" --output text | grep LAMP_AMI_BUILD  # gate 2: READY

TAGS='Tags=[{Key=Project,Value=sc-lb},{Key=Environment,Value=demo}]'
AMI_ID=$(aws ec2 create-image --instance-id "$ID" --name "sc-lb-lamp-ami-$ID" \
  --tag-specifications "ResourceType=image,$TAGS" "ResourceType=snapshot,$TAGS" \
  --query ImageId --output text)
aws ec2 wait image-available --image-ids "$AMI_ID"
aws ec2 describe-images --owners self --image-ids "$AMI_ID" \
  --query 'Images[0].{Image:ImageId,State:State,Public:Public,Name:Name}' --output table
```

</details>

### 2. HTTP limited to one test client

The public network ACL allowed inbound port 80 only from the test client's /32 (`client_cidr`). NACLs are stateless, so outbound rules are needed too: rule 120 let the ALB's responses go back to the client on ephemeral ports (1024–65535), rule 100 let the ALB forward requests to the web servers on port 80, and rules 100 and 110 let the AMI build instance download packages over HTTP and HTTPS. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Public network ACL inbound rules with HTTP restricted to a /32](docs/images/02-public-nacl-inbound-32.png)

![Public network ACL outbound rules for HTTP, HTTPS and ephemeral return traffic](docs/images/02b-public-nacl-outbound.png)

<details>
<summary>Commands: stage 2 deploy and network ACL check</summary>

Defined in [`aws_network_acl.public`](terraform/security.tf#L2), rule 100 uses [`var.client_cidr`](terraform/security.tf#L10).

```bash
# Point stage 2 at the new AMI, then plan and apply.
sed -i.bak -e 's/^create_ami_build_instance *=.*/create_ami_build_instance = false/' \
  -e "s/^web_ami_id *=.*/web_ami_id = \"$AMI_ID\"/" terraform/terraform.tfvars
terraform -chdir=terraform plan -out=asg-alb.tfplan
terraform -chdir=terraform apply asg-alb.tfplan
```

Output:

![Stage 2 apply of the saved plan: 8 added, 4 destroyed, with outputs](docs/images/02a-terraform-stage2-apply.png)

Then the network ACL was checked:

```bash
aws ec2 describe-network-acls --filters Name=tag:Name,Values=sc-lb-public-nacl \
  --query 'NetworkAcls[].Entries[?Egress==`false`].[RuleNumber,PortRange.From,PortRange.To,CidrBlock,RuleAction]' \
  --output table
```

</details>

### 3. Two healthy targets across two AZs

The ALB target group reported two healthy instances, one in eu-west-2a and one in eu-west-2b. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Target group with two healthy targets in two zones](docs/images/03-target-group-healthy-both-azs.png)

<details>
<summary>Commands: target health check</summary>

Defined in [`aws_lb_target_group.web`](terraform/asg-alb.tf#L11) and [`aws_autoscaling_group.web`](terraform/asg-alb.tf#L66).

```bash
TG=$(terraform -chdir=terraform output -raw target_group_arn)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State]' --output table
```

Output:

![describe-target-health showing two healthy targets](docs/images/03a-target-health-cli.png)

</details>

### 4. Requests spread across both instances

Refreshing the page through the ALB alternated between the two instances and zones. Each response showed details the instance read from IMDSv2. ([Runbook step 3](docs/runbook.md#3-deploy-private-web-instances))

![Web page alternating between instances in eu-west-2a and eu-west-2b](docs/images/04-page-different-instance-ids.gif)

<details>
<summary>Commands: page requests through the ALB</summary>

Defined in [`web/index.php`](web/index.php#L26-L28), baked into the AMI by the [user data](scripts/ami-build-user-data.sh.tftpl).

```bash
ALB=$(terraform -chdir=terraform output -raw alb_dns)
for n in {1..12}; do curl --fail --max-time 5 --silent --show-error "http://$ALB/index.php"; done
```

Output:

![curl loop responses alternating between two instances and zones](docs/images/04a-curl-loop-cli.png)

</details>

### 5. Load test completed with no failures

The test sent 1,875 requests over eight minutes. None failed, and p95 latency was 88 ms. The two instances added during scale-out started serving traffic before the test ended. ([Runbook step 4](docs/runbook.md#4-stress-test-and-collect-scaling-evidence))

![Load test JSON results showing requests per instance and zone](docs/images/05-load-test-results.png)

<details>
<summary>Commands: load test in tmux</summary>

Defined in [`scripts/load-test.py`](scripts/load-test.py#L34), which reads the ALB DNS name from [`terraform output`](scripts/load-test.py#L39-L40).

```bash
tmux new -s loadtest
python3 scripts/load-test.py load | tee load-results.json
# Detach with Ctrl+B, then d. Reattach with: tmux attach -t loadtest
```

</details>

### 6. Scale-out alarm fired

Requests per target rose above the target of 60 for three minutes, so the target tracking `AlarmHigh` alarm went into `In alarm`. ([Runbook step 4](docs/runbook.md#watch-scaling-from-your-normal-shell))

![Target tracking AlarmHigh alarm graph crossing the threshold of 60](docs/images/06-cloudwatch-alarm-high-firing.png)

<details>
<summary>Commands: target tracking alarm check</summary>

Defined in [`aws_autoscaling_policy.request_count_target_tracking`](terraform/asg-alb.tf#L102), `ALBRequestCountPerTarget` with [`target_value = 60`](terraform/asg-alb.tf#L112). AWS creates the `AlarmHigh` and `AlarmLow` alarms from this policy.

```bash
ASG=$(terraform -chdir=terraform output -raw asg_name)
aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

</details>

### 7. Group scaled out from two to four

The scaling activity history showed the alarm triggering the policy and two new instances launching. ([Runbook step 4](docs/runbook.md#watch-scaling-from-your-normal-shell))

![Auto Scaling activity history showing desired capacity changing from 2 to 4](docs/images/07-asg-scale-out-activity.png)

In the EC2 console, four `sc-lb-web` instances were running, with the two new ones still initializing.

![EC2 console showing four sc-lb-web instances, two still initializing](docs/images/07b-ec2-four-instances-console.png)

<details>
<summary>Commands: scaling activity check</summary>

Defined in [`aws_autoscaling_group.web`](terraform/asg-alb.tf#L66), [`min_size = 2`](terraform/asg-alb.tf#L69), [`max_size = 4`](terraform/asg-alb.tf#L71).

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

### 8. Group scaled back in after the cooldown

With traffic near zero for 15 minutes, `AlarmLow` fired and the group returned to two instances. ([Runbook step 4](docs/runbook.md#cooldown))

![AlarmLow in ALARM and the group back at two instances](docs/images/08-scale-in-after-cooldown.png)

<details>
<summary>Commands: cooldown and scale-in check</summary>

Defined in the same [target tracking policy](terraform/asg-alb.tf#L102), which scales in through its `AlarmLow` alarm.

```bash
python3 scripts/load-test.py cooldown | tee cooldown-results.json   # inside tmux

aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].{Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,Instances:Instances[*].[InstanceId,LifecycleState]}' \
  --output json
```

</details>

### 9. Teardown removed everything

`terraform destroy` removed all 27 resources, then the cleanup loop deregistered the AMI and deleted its snapshot. ([Runbook step 6](docs/runbook.md#6-teardown))

![Terraform destroy output and the AMI cleanup loop](docs/images/09-teardown-and-ami-cleanup.png)

<details>
<summary>Commands: destroy and AMI cleanup</summary>

Covers everything in [`terraform/`](terraform/). The AMI was created with the AWS CLI, outside Terraform, so the loop removed it.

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

## Run it yourself

**Prerequisites:** an AWS account with an admin role profile, Terraform 1.9+, AWS CLI v2, Python 3.9+ and Bash.

> [!WARNING]
> This creates billable resources, so tear it down when you finish. `terraform destroy` leaves the AMI and its snapshot, so finish with the cleanup loop in the runbook.

```bash
# Stage 1: build the AMI source instance (set client_cidr to your IP /32 first)
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
terraform -chdir=terraform init
terraform -chdir=terraform fmt -check -recursive && terraform -chdir=terraform validate && terraform -chdir=terraform test
terraform -chdir=terraform plan -out=build.tfplan && terraform -chdir=terraform apply build.tfplan
AMI_ID=$(scripts/create-ami.sh)

# Stage 2: set create_ami_build_instance = false and web_ami_id = "$AMI_ID" in tfvars, then deploy
terraform -chdir=terraform plan -out=asg-alb.tfplan && terraform -chdir=terraform apply asg-alb.tfplan
python3 scripts/load-test.py load | tee load-results.json

# Teardown
terraform -chdir=terraform plan -destroy -out=remove.tfplan && terraform -chdir=terraform apply remove.tfplan
```

Full steps, checks and troubleshooting: [docs/runbook.md](docs/runbook.md).
