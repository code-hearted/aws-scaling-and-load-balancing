# Stateless public ACL. The AMI build instance uses outbound HTTP(S) for package repositories.
resource "aws_network_acl" "public" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for s in aws_subnet.public : s.id]
  tags       = { Name = "sc-lb-public-nacl" }
  ingress {
    rule_no    = 100
    protocol   = "tcp"
    action     = "allow"
    cidr_block = var.client_cidr
    from_port  = 80
    to_port    = 80
  }
  ingress {
    rule_no    = 110
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  dynamic "egress" {
    for_each = { http = [100, 80, 80], https = [110, 443, 443], replies = [120, 1024, 65535] }
    content {
      rule_no    = egress.value[0]
      protocol   = "tcp"
      action     = "allow"
      cidr_block = "0.0.0.0/0"
      from_port  = egress.value[1]
      to_port    = egress.value[2]
    }
  }
}
resource "aws_network_acl" "private" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = [for s in aws_subnet.private : s.id]
  tags       = { Name = "sc-lb-private-nacl" }
  dynamic "ingress" {
    for_each = local.zones
    content {
      rule_no    = 100 + ingress.value
      protocol   = "tcp"
      action     = "allow"
      cidr_block = aws_subnet.public[ingress.key].cidr_block
      from_port  = 80
      to_port    = 80
    }
  }
  # With enable_ssm, instances and SSM endpoint interfaces talk HTTPS across the private subnets.
  dynamic "ingress" {
    for_each = var.enable_ssm ? local.private_https_rules : {}
    content {
      rule_no    = ingress.value.rule_no
      protocol   = "tcp"
      action     = "allow"
      cidr_block = ingress.value.cidr
      from_port  = ingress.value.from
      to_port    = ingress.value.to
    }
  }
  dynamic "egress" {
    for_each = local.zones
    content {
      rule_no    = 100 + egress.value
      protocol   = "tcp"
      action     = "allow"
      cidr_block = aws_subnet.public[egress.key].cidr_block
      from_port  = 1024
      to_port    = 65535
    }
  }
  dynamic "egress" {
    for_each = var.enable_ssm ? local.private_https_rules : {}
    content {
      rule_no    = egress.value.rule_no
      protocol   = "tcp"
      action     = "allow"
      cidr_block = egress.value.cidr
      from_port  = egress.value.from
      to_port    = egress.value.to
    }
  }
}
locals {
  # HTTPS requests and their ephemeral replies between the private subnets.
  private_https_rules = merge([
    for key, index in local.zones : {
      "https-${key}"   = { rule_no = 200 + index, cidr = aws_subnet.private[key].cidr_block, from = 443, to = 443 }
      "replies-${key}" = { rule_no = 210 + index, cidr = aws_subnet.private[key].cidr_block, from = 1024, to = 65535 }
    }
  ]...)
}
resource "aws_security_group" "alb" {
  name_prefix = "sc-lb-edge-"
  description = "Test client HTTP access to the ALB"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "sc-lb-alb-sg" }
}
resource "aws_security_group" "web" {
  name_prefix = "sc-lb-web-"
  description = "Web targets reachable from the ALB"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "sc-lb-web-sg" }
}
resource "aws_vpc_security_group_ingress_rule" "alb_from_client" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = var.client_cidr
}
resource "aws_vpc_security_group_egress_rule" "alb_to_web" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.web.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}
resource "aws_vpc_security_group_ingress_rule" "web_from_alb" {
  security_group_id            = aws_security_group.web.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
}
resource "aws_security_group" "ami_build" {
  count       = var.create_ami_build_instance ? 1 : 0
  name_prefix = "sc-lb-ami-build-"
  vpc_id      = aws_vpc.main.id
  description = "Package downloads only"
  tags        = { Name = "sc-lb-ami-build-sg" }
}
resource "aws_vpc_security_group_egress_rule" "ami_build_packages" {
  for_each          = var.create_ami_build_instance ? toset(["80", "443"]) : toset([])
  security_group_id = aws_security_group.ami_build[0].id
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
  cidr_ipv4         = "0.0.0.0/0"
}
