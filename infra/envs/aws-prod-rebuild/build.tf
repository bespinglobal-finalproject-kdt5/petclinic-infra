locals {
  build_name = "petclinic-prod-build"
  build_tags = { project = "petclinic", environment = "prod", component = "management" }
}
resource "aws_instance" "build" {
  ami                         = var.retained.build_ami
  instance_type               = "m7i.large"
  subnet_id                   = var.retained.build_subnet
  associate_public_ip_address = true
  vpc_security_group_ids      = [var.retained.build_sg]
  iam_instance_profile        = var.retained.build_instance_profile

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

resource "aws_vpc_security_group_ingress_rule" "rds" {
  description = "Allow PostgreSQL from the PetClinic build server private IP"

  security_group_id = var.retained.rds_security_group_id
  # 기존 5432 수신 규칙이 재생성 전 빌드 IP를 계속 허용하지 않도록 현재 EC2의 /32를 사용한다.
  cidr_ipv4   = "${aws_instance.build.private_ip}/32"
  ip_protocol = "tcp"
  from_port   = 5432
  to_port     = 5432

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-rds-ingress"
  }
}
