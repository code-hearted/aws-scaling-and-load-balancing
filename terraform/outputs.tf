output "region" {
  value = var.region
}
output "ami_build_instance_id" {
  value = one(aws_instance.ami_build[*].id)
}
output "alb_dns" {
  value = one(aws_lb.web[*].dns_name)
}
output "asg_name" {
  value = one(aws_autoscaling_group.web[*].name)
}
output "target_group_arn" {
  value = one(aws_lb_target_group.web[*].arn)
}
