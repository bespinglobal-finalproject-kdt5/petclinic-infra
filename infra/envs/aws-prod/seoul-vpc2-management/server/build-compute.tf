resource "aws_instance" "build" {
  ami                         = var.ubuntu_ami_id
  instance_type               = "m7i.large"
  subnet_id                   = var.build_subnet_id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.build.id]
  iam_instance_profile        = aws_iam_instance_profile.build.name

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    delete_on_termination = true
    tags                  = merge(local.tags, { Name = "${local.build_name}-root" })
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags       = merge(local.tags, { Name = "${local.build_name}-server" })
  depends_on = [aws_iam_role_policy_attachment.build_ssm]
}

resource "aws_eip" "build" {
  domain   = "vpc"
  instance = aws_instance.build.id
}
