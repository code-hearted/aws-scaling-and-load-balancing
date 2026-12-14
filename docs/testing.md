# Testing

How the project was tested, from static checks before deployment to live tests in eu-west-2. Screenshots and commands for each live test are in the README [Results](../README.md#results).

## Static checks

Run before any apply, with no AWS access needed. The mocked tests use Terraform's `mock_provider`, so they plan both stages without creating anything.

```bash
terraform -chdir=terraform fmt -check -recursive
terraform -chdir=terraform validate
terraform -chdir=terraform test
```

```text
Success! The configuration is valid.

tests/stages.tftest.hcl... in progress
  run "ami_build_stage"... pass
  run "asg_alb_stage"... pass
  run "ssm_debug_access"... pass
tests/stages.tftest.hcl... tearing down
tests/stages.tftest.hcl... pass

Success! 3 passed, 0 failed.
```

| Mocked test | What it asserts |
| --- | --- |
| `ami_build_stage` | Stage 1 creates only the build instance and network, with no ALB or Auto Scaling group. |
| `asg_alb_stage` | Stage 2 removes the build instance, uses two private subnets with no public IPs, sets min 2 and max 4 with ELB health checks, requires IMDSv2 on the custom AMI, and creates the CloudWatch dashboard. |
| `ssm_debug_access` | `enable_ssm = true` adds the instance profile and the three Session Manager endpoints. |

## Live tests

| # | Test | Pass criteria | Result | Evidence |
| --- | --- | --- | --- | --- |
| 1 | Private AMI built and captured | Build instance stops itself, system log shows `LAMP_AMI_BUILD_READY`, AMI is `available` and private. | Passed | [Result 1](../README.md#1-private-ami-built-and-captured) |
| 2 | HTTP limited to one test client | Public NACL allows port 80 in only from `client_cidr`, with outbound rules for return traffic. | Passed | [Result 2](../README.md#2-http-limited-to-one-test-client) |
| 3 | Two healthy targets across two AZs | Two targets report `healthy`, one in each zone. | Passed | [Result 3](../README.md#3-two-healthy-targets-across-two-azs) |
| 4 | Requests spread across both instances | Repeated requests return different instance IDs and zones. | Passed | [Result 4](../README.md#4-requests-spread-across-both-instances) |
| 5 | Load test completed with no failures | Zero failed requests. Result: 1,875 succeeded, 0 failed, p95 87 ms. | Passed | [Result 5](../README.md#5-load-test-completed-with-no-failures) |
| 6 | Scale-out alarm fired | Target tracking `AlarmHigh` goes into `In alarm` when requests per target stay above 60. | Passed | [Result 6](../README.md#6-scale-out-alarm-fired) |
| 7 | Group scaled out from two to four | Activity history shows the alarm as the cause, and four instances reach `InService`. | Passed | [Result 7](../README.md#7-group-scaled-out-from-two-to-four) |
| 8 | Group scaled back in after the cooldown | `AlarmLow` fires during low traffic and the group returns to two instances. | Passed | [Result 8](../README.md#8-group-scaled-back-in-after-the-cooldown) |
| 9 | Teardown removed everything | `terraform destroy` removes all resources, and no AMI or snapshot tagged `Project=sc-lb` remains. | Passed | [Result 9](../README.md#9-teardown-removed-everything) |

> [!NOTE]
> `enable_ssm` was covered by the mocked test only. It was not deployed live in this run.
