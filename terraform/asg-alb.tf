resource "aws_lb" "web" {
  count                      = local.deploy_web_tier ? 1 : 0
  name                       = "sc-lb-alb"
  internal                   = false
  load_balancer_type         = "application"
  drop_invalid_header_fields = true
  security_groups            = [aws_security_group.alb.id]
  subnets                    = [for s in aws_subnet.public : s.id]
  depends_on                 = [aws_route_table_association.public]
}
resource "aws_lb_target_group" "web" {
  count                = local.deploy_web_tier ? 1 : 0
  name_prefix          = "sc-lb-"
  target_type          = "instance"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30
  health_check {
    path                = "/index.php"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}
resource "aws_lb_listener" "http" {
  count             = local.deploy_web_tier ? 1 : 0
  load_balancer_arn = aws_lb.web[0].arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web[0].arn
  }
}
resource "aws_launch_template" "web" {
  count         = local.deploy_web_tier ? 1 : 0
  name_prefix   = "sc-lb-web-lt-"
  image_id      = var.web_ami_id
  instance_type = "t3.micro"
  dynamic "iam_instance_profile" {
    for_each = aws_iam_instance_profile.ssm[*].arn
    content {
      arn = iam_instance_profile.value
    }
  }
  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.web.id]
    delete_on_termination       = true
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  credit_specification {
    cpu_credits = "standard"
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Project = "sc-lb", Environment = "demo" }
  }
}
resource "aws_autoscaling_group" "web" {
  count                     = local.deploy_web_tier ? 1 : 0
  name_prefix               = "sc-lb-web-asg-"
  min_size                  = 2
  desired_capacity          = 2
  max_size                  = 4
  default_instance_warmup   = 120
  health_check_type         = "ELB"
  health_check_grace_period = 180
  vpc_zone_identifier       = [for s in aws_subnet.private : s.id]
  target_group_arns         = [aws_lb_target_group.web[0].arn]
  min_elb_capacity          = 2
  enabled_metrics           = ["GroupDesiredCapacity", "GroupInServiceInstances"]
  launch_template {
    id      = aws_launch_template.web[0].id
    version = tostring(aws_launch_template.web[0].latest_version)
  }
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }
  dynamic "tag" {
    for_each = { Name = "sc-lb-web", Project = "sc-lb", Environment = "demo" }
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }
  lifecycle {
    ignore_changes = [desired_capacity]
  }
  depends_on = [aws_lb_listener.http, aws_network_acl.private, aws_vpc_security_group_ingress_rule.web_from_alb, aws_vpc_security_group_egress_rule.alb_to_web, aws_vpc_endpoint.ssm]
}
resource "aws_autoscaling_policy" "request_count_target_tracking" {
  count                  = local.deploy_web_tier ? 1 : 0
  name                   = "sc-lb-request-count-target-tracking"
  autoscaling_group_name = aws_autoscaling_group.web[0].name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.web[0].arn_suffix}/${aws_lb_target_group.web[0].arn_suffix}"
    }
    target_value = 60
  }
}
