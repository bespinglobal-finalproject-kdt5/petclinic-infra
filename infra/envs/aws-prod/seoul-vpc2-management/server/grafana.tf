resource "aws_instance" "grafana" {
  ami                         = var.ubuntu_ami_id
  instance_type               = "t3.large"
  subnet_id                   = var.management_subnet_id
  private_ip                  = var.grafana_private_ip
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.grafana.id]
  iam_instance_profile        = aws_iam_instance_profile.grafana.name

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    delete_on_termination = true
    tags                  = merge(local.tags, { Name = "${local.grafana_name}-root" })
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = merge(local.tags, { Name = "${local.grafana_name}-server" })
  depends_on = [
    aws_iam_role_policy_attachment.grafana_ssm,
    aws_iam_role_policy_attachment.grafana_cloudwatch_read_only,
    aws_vpc_endpoint.ssm
  ]

  user_data = templatefile("${path.module}/grafana-user-data.sh.tftpl", {
    compose_yml            = file("${path.module}/../../../../observability-ec2/docker/docker-compose.yml")
    prometheus_yml         = file("${path.module}/../../../../observability-ec2/docker/prometheus.yml")
    loki_yaml              = file("${path.module}/../../../../observability-ec2/docker/loki-config.yaml")
    grafana_admin_password = var.grafana_admin_password
  })
  # EC2 runs this bootstrap on first launch. A template edit must not recycle
  # the running Grafana host or its delete-on-termination data volume.
  lifecycle {
    ignore_changes = [user_data, user_data_replace_on_change]
  }
}

resource "aws_security_group" "grafana" {
  name        = "${local.grafana_name}-sg"
  description = "Grafana host using Session Manager"
  vpc_id      = var.vpc_id
  tags        = merge(local.tags, { Name = "${local.management_name}-grafana-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "grafana_http_ui" {
  security_group_id = aws_security_group.grafana.id
  cidr_ipv4         = "10.20.0.0/24"
  ip_protocol       = "tcp"
  from_port         = 3000
  to_port           = 3000
}

resource "aws_vpc_security_group_ingress_rule" "grafana_loki" {
  security_group_id = aws_security_group.grafana.id
  cidr_ipv4         = "10.10.0.0/22"
  ip_protocol       = "tcp"
  from_port         = 3100
  to_port           = 3100
}

resource "aws_vpc_security_group_ingress_rule" "grafana_prometheus" {
  security_group_id = aws_security_group.grafana.id
  cidr_ipv4         = "10.10.0.0/22"
  ip_protocol       = "tcp"
  from_port         = 9090
  to_port           = 9090
}



resource "aws_iam_role" "grafana" {
  name = "${local.grafana_name}-ssm"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
  tags = merge(local.tags, { Name = "${local.grafana_name}-ssm" })
}

resource "aws_iam_role_policy_attachment" "grafana_ssm" {
  role       = aws_iam_role.grafana.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "grafana" {
  name = aws_iam_role.grafana.name
  role = aws_iam_role.grafana.name
  tags = merge(local.tags, { Name = "${local.grafana_name}-ssm" })
}

resource "aws_iam_role_policy_attachment" "grafana_cloudwatch_read_only" {
  role       = aws_iam_role.grafana.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"
}


resource "aws_vpc_security_group_egress_rule" "grafana_https" {
  security_group_id = aws_security_group.grafana.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "AWS API, EKS private API and HTTPS downloads"
}

resource "aws_vpc_security_group_egress_rule" "grafana_http" {
  security_group_id = aws_security_group.grafana.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  description       = "Ubuntu package downloads and public ALB tests"
}
