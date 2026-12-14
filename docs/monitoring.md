# Monitoring

What the stack measures, what alerts on it, and where to look. Monitoring uses CloudWatch metrics and alarms only.

## Metrics

| Metric | Source | What it shows |
| --- | --- | --- |
| `RequestCount` | ALB | Total requests through the load balancer per minute. |
| `HTTPCode_Target_2XX_Count` / `HTTPCode_Target_5XX_Count` / `HTTPCode_ELB_5XX_Count` | ALB | Successful responses, server errors from the web servers, and errors from the ALB itself. |
| `RequestCountPerTarget` | ALB | Requests each web server handled per minute. The scaling policy targets 60. |
| `TargetResponseTime` | ALB | Average time the web servers took to answer. |
| `HealthyHostCount` / `UnHealthyHostCount` | ALB target group | How many targets passed or failed the health check. |
| `GroupDesiredCapacity` / `GroupInServiceInstances` | Auto Scaling group | How many instances the group wanted, and how many were serving. |

ALB and EC2 metrics come from basic monitoring at no charge. The two Auto Scaling group metrics are turned on with `enabled_metrics` and are also free.

## Alerts

| Alarm | Fires when |
| --- | --- |
| `sc-lb-alb-slow-targets` | Average response time is over 1 second for two consecutive minutes. |
| `sc-lb-alb-unhealthy-targets` | At least one target is unhealthy for two consecutive minutes. |
| Target tracking `AlarmHigh` | Requests per target stay above 60, so the group scales out. |
| Target tracking `AlarmLow` | Requests per target stay well below 60, so the group scales in. |

AWS creates and manages the two target tracking alarms from the scaling policy. Alarms change state in CloudWatch but notify no one, since no SNS topic is configured.

## Dashboard

Terraform creates `sc-lb-dashboard` in the web stage. Its link is in the `dashboard_url` output:

```bash
terraform -chdir=terraform output -raw dashboard_url
```

It has six widgets: total requests with 2XX and 5XX counts, requests per target with the 60 target line, response time with the 1-second alarm line, healthy and unhealthy targets, Auto Scaling group capacity, and the state of the two health alarms.

> [!NOTE]
> The dashboard was added after the documented run, so there's no screenshot of it yet. One will be added after the next rebuild. The first 3 dashboards in an account are free.

## Logs

The only log used was the EC2 system log of the build instance, read with `aws ec2 get-console-output` to check for the `LAMP_AMI_BUILD_READY` marker before capturing the AMI.

> [!WARNING]
> **Not collected:** ALB access logs (who requested what), Apache logs from the web instances (no CloudWatch agent), and notifications for alarms. A production service would send these to S3 or CloudWatch Logs and route alarms to SNS.
