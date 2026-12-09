mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-west-2a", "eu-west-2b"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
}
variables {
  client_cidr = "192.0.2.1/32"
}
run "ami_build_stage" {
  command = plan
  assert {
    condition     = length(aws_instance.ami_build) == 1 && length(aws_lb.web) == 0 && length(aws_autoscaling_group.web) == 0
    error_message = "Build stage must create only the AMI build instance and network."
  }
}
run "asg_alb_stage" {
  command = plan
  variables {
    create_ami_build_instance = false
    web_ami_id                = "ami-0123456789abcdef0"
  }
  assert {
    condition     = length(aws_instance.ami_build) == 0 && length(aws_subnet.private) == 2 && alltrue([for subnet in aws_subnet.private : subnet.map_public_ip_on_launch == false])
    error_message = "The Auto Scaling group should span two private subnets with the AMI build instance removed."
  }
  assert {
    condition     = aws_autoscaling_group.web[0].min_size == 2 && aws_autoscaling_group.web[0].max_size == 4 && aws_autoscaling_group.web[0].health_check_type == "ELB"
    error_message = "Expected bounded capacity and ELB health checks."
  }
  assert {
    condition     = aws_launch_template.web[0].image_id == var.web_ami_id && aws_launch_template.web[0].metadata_options[0].http_tokens == "required"
    error_message = "The launch template must use the custom AMI and IMDSv2."
  }
}
run "ssm_debug_access" {
  command = plan
  variables {
    create_ami_build_instance = false
    web_ami_id                = "ami-0123456789abcdef0"
    enable_ssm                = true
  }
  assert {
    condition     = length(aws_vpc_endpoint.ssm) == 3 && length(aws_iam_instance_profile.ssm) == 1 && length(aws_launch_template.web[0].iam_instance_profile) == 1
    error_message = "enable_ssm must create the instance profile and the ssm, ssmmessages and ec2messages endpoints."
  }
}
