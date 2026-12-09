data "aws_ssm_parameter" "al2023" {
  count = var.create_ami_build_instance ? 1 : 0
  name  = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
resource "aws_instance" "ami_build" {
  count                                = var.create_ami_build_instance ? 1 : 0
  ami                                  = data.aws_ssm_parameter.al2023[0].value
  instance_type                        = "t3.small"
  subnet_id                            = aws_subnet.public["a"].id
  associate_public_ip_address          = true
  vpc_security_group_ids               = [aws_security_group.ami_build[0].id]
  instance_initiated_shutdown_behavior = "stop"
  iam_instance_profile                 = one(aws_iam_instance_profile.ssm[*].name)
  user_data = templatefile("${path.module}/../scripts/ami-build-user-data.sh.tftpl", {
    page_b64 = filebase64("${path.module}/../web/index.php")
  })
  user_data_replace_on_change = true
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 12
    delete_on_termination = true
  }
  tags       = { Name = "sc-lb-ami-build-instance" }
  depends_on = [aws_route_table_association.public, aws_network_acl.public, aws_vpc_security_group_egress_rule.ami_build_packages]
}
