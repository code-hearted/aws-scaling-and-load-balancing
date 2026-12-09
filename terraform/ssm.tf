# Optional Session Manager access for debugging (var.enable_ssm).
# The AMI build instance reaches SSM over the internet from its public subnet. The web instances
# are private with no NAT gateway, so they need interface endpoints for
# ssm, ssmmessages and ec2messages inside the VPC.
locals {
  ssm_endpoints = var.enable_ssm ? toset(["ssm", "ssmmessages", "ec2messages"]) : toset([])
}

data "aws_iam_policy_document" "ec2_assume" {
  count = var.enable_ssm ? 1 : 0
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ssm" {
  count              = var.enable_ssm ? 1 : 0
  name_prefix        = "sc-lb-ssm-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume[0].json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  count      = var.enable_ssm ? 1 : 0
  role       = aws_iam_role.ssm[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ssm" {
  count       = var.enable_ssm ? 1 : 0
  name_prefix = "sc-lb-ssm-"
  role        = aws_iam_role.ssm[0].name
}

resource "aws_security_group" "endpoints" {
  count       = var.enable_ssm ? 1 : 0
  name_prefix = "sc-lb-endpoints-"
  description = "HTTPS from web instances to SSM interface endpoints"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "sc-lb-ssm-endpoints-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_web" {
  count                        = var.enable_ssm ? 1 : 0
  security_group_id            = aws_security_group.endpoints[0].id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_egress_rule" "web_to_endpoints" {
  count                        = var.enable_ssm ? 1 : 0
  security_group_id            = aws_security_group.web.id
  referenced_security_group_id = aws_security_group.endpoints[0].id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_endpoint" "ssm" {
  for_each            = local.ssm_endpoints
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for s in aws_subnet.private : s.id]
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true
  tags                = { Name = "sc-lb-${each.key}" }
}
