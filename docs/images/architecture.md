# Architecture and design decisions

This project assumes one demonstration deployment per account and region. The repository is named `aws-scaling-and-load-balancing`. AWS resource names start with `sc-lb-` for scaling and load balancing.

| Component | Name or pattern | Responsibility |
| --- | --- | --- |
| Load balancer | `sc-lb-alb` | Accept HTTP requests from the test client's public IPv4 /32 (`client_cidr`). |
| Launch template and group | `sc-lb-web-lt-*`, `sc-lb-web-asg-*` | Version the server configuration and maintain capacity. Generated suffixes support replacement. |
| Subnets | `sc-lb-public-a/b`, `sc-lb-private-a/b` | Letters are deployment slots. Terraform resolves their actual AWS zone names. |
| Security groups and network ACLs | `sc-lb-alb-sg`, `sc-lb-web-sg`, `sc-lb-ami-build-sg`, `sc-lb-ssm-endpoints-sg` (only with `enable_ssm`), `sc-lb-public-nacl`, `sc-lb-private-nacl` | Name tags make each firewall layer easy to find in the console. |
| Cost allocation | `Project=sc-lb`, `Environment=demo` | Attribute costs where the service supports tagging. The CLI tags both the image and its backing snapshot. |

**Wording:** the machine allowed through the /32 rule is the **test client**, matching the `client_cidr` variable. Don't call it the operator or the user.

![Architecture of the AWS scaling and load balancing project](architecture.png)

The numbers on the diagram match these steps:

1. Use a temporary Amazon EC2 instance in a public subnet to install Apache, PHP 8.5 and MariaDB 11.4, test the page over localhost and power off.
2. Create a private Amazon Machine Image (AMI) from the stopped instance, and reference it in an EC2 launch template that requires IMDSv2.
3. Restrict HTTP access to the test client's IPv4 /32 with network ACLs and security groups, and route requests through the internet gateway.
4. Use an internet-facing Application Load Balancer to distribute requests to web servers spread across two Availability Zones, with health checks on /index.php.
5. Use an Amazon EC2 Auto Scaling group to run two to four web servers in private subnets. Each page reads its instance ID, Region and Availability Zone from IMDSv2.
6. Use Amazon CloudWatch metrics with a target tracking policy to scale on ALB requests per target, and CloudWatch alarms to flag slow or unhealthy targets.

Not shown: an optional `enable_ssm` setting adds Session Manager through VPC interface endpoints, for debugging private instances without a NAT gateway. It's in the code and covered by a mocked Terraform test, but wasn't deployed in this run.

## Network and access

| Tier | CIDRs | Route and controls |
| --- | --- | --- |
| Public | 10.42.0.0/24 and 10.42.1.0/24 | Default route to the internet gateway. The ALB spans both subnets. Only the temporary AMI build instance requests a public instance address. |
| Private | 10.42.10.0/24 and 10.42.11.0/24 | VPC-local route only. The ALB forwards to port 80 over private addresses. Web security groups accept that port only from the ALB security group. |

The public ACL permits client HTTP, package downloads and ephemeral return traffic. The private ACL permits port 80 from the two public subnets and ephemeral replies to those subnets. ACLs apply in both directions. Security groups track connections. No SSH key or inbound administrative port is configured. The AMI contains all runtime dependencies, so private instances can serve requests without a NAT gateway.

## Compute and storage

Apache serves PHP through PHP-FPM. MariaDB is installed as part of the LAMP base but is not used by the page and accepts no network connections. On each request the page reads the instance ID, Region and zone from IMDSv2. A real workload with shared writes would need a separate durable data store. The demonstration uses HTTP restricted to one test client. A public service carrying user data would use HTTPS with a certificate and domain.

Run Terraform and the AMI capture command with the AWS CLI profile for your existing admin role. The temporary AMI build instance verifies LAMP over localhost and writes a success marker to the EC2 console. The web instances read their identity from IMDSv2. Neither operation requires an EC2 instance profile. An optional `enable_ssm` setting adds a Session Manager instance profile and the VPC interface endpoints that private instances need for debugging. It is off by default and wasn't used in the documented run.

## Scaling and alarms

The policy target is 60 requests per healthy target per minute. At four sustained requests per second, two targets would initially receive roughly 120 requests each per minute. Four targets would receive roughly 60 each. This deliberately low target makes scaling observable at modest traffic. It is a teaching threshold; a production target requires latency, saturation and capacity measurements.

Instance warmup is 120 seconds, and the ELB health-check grace period is 180 seconds. The target group's readiness check exercises Apache, PHP and the instance metadata lookup. A failure in any of them can therefore trigger EC2 replacement after the grace period. The ALB also measures backend latency. CloudWatch raises a latency alarm after two active one-minute periods averaging over one second, and an unhealthy-target alarm after two periods with at least one unhealthy target. Alarm state and history are visible in CloudWatch. Email or paging would require a notification destination.

## AWS references

- [Amazon Linux 2023 LAMP setup](https://docs.aws.amazon.com/linux/al2023/ug/ec2-lamp-amazon-linux-2023.html)
- [ALB target health checks](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/target-group-health-checks.html)
- [EC2 Auto Scaling target tracking](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html)
