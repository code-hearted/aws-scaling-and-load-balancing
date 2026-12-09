# Scaling and Load Balancing using iac

Build a reusable Amazon Machine Image (AMI), distribute HTTP requests across private EC2 instances in two Availability Zones, and observe EC2 Auto Scaling respond to a controlled increase in demand. The web page prints the responding instance ID, Region and Availability Zone.

## Architecture

```mermaid
flowchart TD
    C["Client at approved IPv4 address"] --> ALB["Internet-facing Application Load Balancer"]
    ALB --> TG["HTTP target group"]
    ASG["EC2 Auto Scaling group"] -->|registers instances| TG
    TG --> A["Private LAMP instance in zone A"]
    TG --> B["Private LAMP instance in zone B"]
    ALB --> CW["CloudWatch request metric"]
    CW -->|target tracking| ASG
```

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

1. **Install the LAMP stack.** `dnf` installs Apache, PHP 8.5 with PHP-FPM, and MariaDB 11.4 from the Amazon Linux 2023 repositories. MariaDB is configured with `skip-networking` because the page doesn't use a database. It stays in the image so the stack is a complete LAMP base.
2. **Allow the page to reach instance metadata.** The SELinux boolean `httpd_can_network_connect` lets PHP call the metadata endpoint.
3. **Install the page and start the services.** Apache, PHP-FPM and MariaDB are enabled, so they also start on every instance launched from the AMI.
4. **Test before capture.** The script requests the page over localhost and continues only if it returns the instance details. Any failed step writes `LAMP_AMI_BUILD_FAILED` to the EC2 console. Success writes `LAMP_AMI_BUILD_READY`, which [`scripts/create-ami.sh`](scripts/create-ami.sh) waits for before it creates the image.
5. **Clean the instance and power off.** `cloud-init clean --logs`, emptying `/etc/machine-id` and deleting the SSH host keys remove everything that identifies the AMI build instance. Each instance launched from the AMI then gets its own machine ID and host keys, and cloud-init runs fresh on it.

### How the page finds its instance ID, Region and zone

On every request, `index.php` calls the EC2 instance metadata service (IMDSv2) at `169.254.169.254`. It first sends a `PUT` to `/latest/api/token` for a short-lived session token. Then it reads `instance-id`, `placement/region` and `placement/availability-zone` with that token. The metadata service is a link-local endpoint on the instance itself, so it needs no IAM role, no credentials and no AWS API call, and it works from private subnets without a NAT gateway. The launch template requires IMDSv2 tokens and sets the response hop limit to 1, which works because Apache runs directly on the instance. If the lookup fails, the page returns HTTP 503 so the load balancer marks the target unhealthy.

## Start here

1. Read the [design and naming conventions](docs/architecture.md).
2. Follow the [runbook](docs/runbook.md) to select your existing admin role profile, build the image and deploy the load balancer and Auto Scaling group.
3. Run the load test and record your observations before teardown.
4. Complete the [FinOps worksheet](docs/finops.md).

Terraform source is in `terraform/`. The image build and test client are in `scripts/`. Run the Terraform formatting check, validation and mocked tests locally by following step 2 of the runbook. Live measurements belong to the AWS account and time window in which the project is deployed.
