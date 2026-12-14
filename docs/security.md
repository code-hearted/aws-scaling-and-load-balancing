# Security

How access was controlled in the demonstration deployment, and what would change for production.

## Authentication

Terraform and the AWS CLI ran with the AWS CLI profile for an existing admin role.

The instances have no SSH key pair, no inbound administrative port and no instance profile. The build instance proves itself through a marker in the EC2 console log, and the web instances read their identity from IMDSv2, so neither needs AWS credentials.

> [!NOTE]
> The optional `enable_ssm` setting adds an instance profile with `AmazonSSMManagedInstanceCore` and VPC interface endpoints for Session Manager. It is off by default and was not used in this run.

## Permissions

The admin role covered everything the deployment touched:

- **EC2 and VPC:** network, security groups, NACLs, instances, launch template, AMI and snapshot.
- **Elastic Load Balancing:** the ALB, target group and listener.
- **Auto Scaling and CloudWatch:** the group, scaling policy and alarms.
- **SSM Parameter Store (read):** the public Amazon Linux 2023 AMI parameter.
- **IAM:** only with `enable_ssm`. Auto Scaling and ELB also use their AWS service-linked roles.

> [!TIP]
> In production, run Terraform with a least-privilege role scoped to these services and the `Project = sc-lb` tag, ideally assumed from CI rather than a personal admin profile.

## Controls

| Layer | Control |
| --- | --- |
| Network edge | The public NACL and ALB security group allow HTTP only from the test client's IPv4 /32 (`client_cidr`, validated to be a /32). |
| Web tier | Instances sit in private subnets with no public IP, no NAT gateway and only the VPC-local route. Their security group accepts port 80 only from the ALB security group. |
| Private NACL | Port 80 in from the two public subnets, ephemeral replies back to them, nothing else. |
| Build instance | Outbound only, on ports 80 and 443 to download packages. No inbound rules. Removed after the AMI was captured. |
| Instance metadata | IMDSv2 required, with a response hop limit of 1. |
| Database | MariaDB runs with `skip-networking`, so port 3306 is closed and only local socket clients can connect. |
| Storage | The build instance's root volume is encrypted, so the AMI snapshot and every web instance volume launched from it are encrypted too. |

## Known gaps

> [!WARNING]
> - **HTTP only.** The ALB has no HTTPS listener. A public service carrying user data needs a domain, an ACM certificate and an HTTPS listener, with HTTP redirected to HTTPS.
> - **Admin role.** The deployment used broad admin permissions instead of a least-privilege role.
> - **No WAF or access logs.** The /32 restriction limits exposure for the demo, but a public ALB would need AWS WAF and ALB access logging.
