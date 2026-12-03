resource "aws_instance" "build" {
  ami                         = local.build_ami
  instance_type               = "m7i.large"
  subnet_id                   = local.build_subnet
  associate_public_ip_address = true
  vpc_security_group_ids      = [local.build_sg]
  iam_instance_profile        = local.build_instance_profile

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    delete_on_termination = true
    tags                  = merge(local.build_tags, { Name = "${local.build_name}-root" })
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = merge(local.build_tags, { Name = "${local.build_name}-server" })
}

resource "aws_eip" "build" {
  domain   = "vpc"
  instance = aws_instance.build.id
}
