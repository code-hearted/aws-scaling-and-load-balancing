# FinOps for one scaling demonstration

Use **cost per 1,000 successful test requests** alongside successful-request p95 latency and error rate. Also report the total cost of the build and the full demonstration. A deliberately short exercise includes fixed charges, so state which costs belong to the measurement window.

## Before deployment

1. Choose the region, billing currency and a spending target. Record the expected AMI build, Auto Scaling group and observation durations.
2. Create an AWS Budget for the account or project and configure an email alert. For project-level reporting, activate the `Project` cost allocation tag early. Billing and budget reporting can lag; use teardown to stop resources when the exercise finishes.
3. Price these quantities with the AWS Pricing Calculator. Enter a date and unit price for your chosen region.

| Cost driver | Quantity to estimate | Unit price | Estimated | Actual |
| --- | --- | --- | --- | --- |
| AMI build instance | One t3.small × running hours during the AMI build | | | |
| Private web instances | Two t3.micro baseline instances × Auto Scaling group hours, plus extra instance-hours during scale-out | | | |
| Application Load Balancer | ALB hours plus billable LCU usage | | | |
| Public IPv4 | ALB public address-hours plus AMI build instance public address-hours | | | |
| gp3 volumes | 12 GiB per instance × its volume lifetime, converted to GB-months using the pricing convention | | | |
| Image snapshots | Billable stored snapshot data × retention time | | | |
| CloudWatch | Billable alarms and other billable monitoring usage | | | |
| Data transfer | Billable traffic under the regional pricing terms | | | |

Worked quantity example: two baseline instances running for one hour contribute 2 instance-hours. Two additional instances running for 15 minutes contribute 0.5 instance-hours. Enter 2.5 web instance-hours, then add the AMI build instance separately. These quantities are illustrative.

## Decisions to evaluate

- **Build dependencies into the AMI once.** Private targets need only the ALB, local services and instance metadata while serving. This design avoids NAT gateway hourly and processing charges. The trade-off is an image rebuild and rolling refresh for updates.
- **Keep two instances for resilience.** Measure the cost of this baseline separately from the extra instances used during the test. The four-instance maximum bounds the Auto Scaling group size. Other services and retained storage still incur their own charges.
- **Remove the AMI build instance after capture.** Its root volume continues to incur storage charges while the instance is stopped. Removing the Terraform-owned AMI build instance releases its source volume. Retaining the AMI still retains a billable snapshot.

## After teardown

Filter Cost Explorer by date, region and project tag where available. Compare with an account-level service breakdown to identify costs that did not inherit the tag, particularly traffic, monitoring and public addresses. Use an isolated account or explain the allocation method. Record service charges before credits and net charges after credits. Include the cutoff time for retained snapshots.

| Metric | Your result |
| --- | --- |
| UTC build and deployment window | |
| Budget / estimated spend / actual spend | |
| Largest difference and explanation | |
| Successful requests / failed requests / p95 | |
| Attributable cost per 1,000 successful requests | |
| Peak and final in-service capacity | |
| Cleanup evidence and any retained charges | |

Compute the unit cost as `1,000 × attributable spend / successful requests` using the same scope for numerator and denominator. If billing granularity does not isolate an eight-minute test, report the whole demonstration window or label the shorter-window allocation as an estimate.

## Pricing references

- [AWS Pricing Calculator](https://calculator.aws/)
- [EC2 On-Demand](https://aws.amazon.com/ec2/pricing/on-demand/) and [Elastic Block Store](https://aws.amazon.com/ebs/pricing/)
- [Elastic Load Balancing](https://aws.amazon.com/elasticloadbalancing/pricing/) and [VPC public IPv4](https://aws.amazon.com/vpc/pricing/)
- [Amazon CloudWatch](https://aws.amazon.com/cloudwatch/pricing/)
