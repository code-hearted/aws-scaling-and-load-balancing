resource "aws_cloudwatch_metric_alarm" "slow_target_response" {
  count               = local.deploy_web_tier ? 1 : 0
  alarm_name          = "${aws_lb.web[0].name}-slow-targets"
  alarm_description   = "Average backend response time exceeds one second in two consecutive active minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = { LoadBalancer = aws_lb.web[0].arn_suffix, TargetGroup = aws_lb_target_group.web[0].arn_suffix }
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}
resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  count               = local.deploy_web_tier ? 1 : 0
  alarm_name          = "${aws_lb.web[0].name}-unhealthy-targets"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = aws_lb.web[0].arn_suffix, TargetGroup = aws_lb_target_group.web[0].arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}
