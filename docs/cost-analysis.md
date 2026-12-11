# Cost analysis (FinOps)

Estimated cost of the real deployment: building the AMI, running the stack, load testing it and tearing it down. Prices are on-demand rates for eu-west-2 (London) in USD, from the AWS Pricing Calculator.

| Measure | Estimated cost |
| --- | --- |
| Full run, build to teardown | ~$0.12 |
| Per 1,000 successful requests through the ALB (whole stack cost, including the Auto Scaling group) | ~$0.06 |
| Same stack left running for a month | ~$47 at 2 instances, ~$67 at 4 |

The run was deployed on a Free Tier account, so the actual bill was lower than these on-demand estimates.

> [!NOTE]
> **Key terms**
> - **On-demand:** pay per second, with no commitment.
> - **LCU (Load Balancer Capacity Unit):** how ALB traffic is billed, on top of the hourly rate.
> - **Unit cost:** spend per 1,000 successful requests.
> - **Cost allocation tag:** a tag (`Project = sc-lb`) that lets billing tools filter cost by project.

## Cost breakdown

About 1.5 hours of stack time, an 8-minute load test and two extra instances for about 15 minutes. The build and teardown times are estimates.

| Cost driver | Usage | Rate | Cost |
| --- | --- | --- | --- |
| Web instances (t3.micro) | 2 × 1.5 h + 2 extra × 0.3 h = 3.6 instance-hours | $0.0118/h | $0.042 |
| Application Load Balancer | 1.5 h, under 0.2 LCU | $0.02646/h + $0.0084/LCU-h | $0.042 |
| ALB public IPv4 | 1 per zone, 2 × 1.5 h | $0.005/h | $0.015 |
| Build instance public IPv4 | 1 auto-assigned address × 0.5 h | $0.005/h | $0.003 |
| AMI build instance (t3.small) | 0.5 h | $0.0236/h | $0.012 |
| gp3 volumes and AMI snapshot | 12 GiB per instance, snapshot for ~2 h | $0.0928 and $0.053 per GB-month | $0.007 |
| CloudWatch alarms, Auto Scaling, data transfer | 4 alarms, 2 group metrics, a few MB | Free allowance or no charge | $0.00 |
| **Total** | | | **~$0.12** |

The ALB and web instances were two-thirds of the cost. Both bill for time running, not traffic, so a short run and a prompt teardown saved the most. During the 8-minute test window alone, the cost was about $0.009, or $0.005 per 1,000 requests.

## If it ran all month

| 730 hours, no free tier | 2 instances | 4 instances |
| --- | --- | --- |
| t3.micro instances | $17.23 | $34.46 |
| ALB hours | $19.32 | $19.32 |
| ALB public IPv4 (2 addresses) | $7.30 | $7.30 |
| gp3 volumes, snapshot and alarms | $3.27 | $5.49 |
| **Total per month** | **~$47** | **~$67** |

Add about $6 a month for each LCU of steady traffic. The ALB and its IPs cost about $27 a month even when idle.

## Decisions that kept the cost down

- **No NAT gateway or VPC endpoints.** Dependencies were baked into the AMI, so the private instances needed no outbound access. That avoided the hourly and per-GB charges of both a NAT gateway and interface endpoints.
- **Scale on demand.** Target tracking ran two extra instances only for about 15 minutes, while the load test needed them.
- **Remove what isn't serving.** The build instance was removed after the AMI was captured, and the AMI and snapshot were removed at teardown.
- **Small instances.** t3.micro handled the test, which exercised the scaling policy, not maximum throughput.

> [!TIP]
> **Checking the real bill:** Activate the `Project` cost allocation tag before deploying, then filter Cost Explorer by `Project = sc-lb` and the deployment date. Actual spend for this run wasn't captured and will be added after the next rebuild.
