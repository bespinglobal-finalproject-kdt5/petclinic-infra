resource "aws_instance" "grafana" {
  ami           = var.ubuntu_ami_id
  instance_type = "t3.large"
  subnet_id     = var.management_subnet_id
  # 기존 PROD에는 현재 사용 중인 주소를 넘긴다. 예전 코드에 적힌 다른 주소를 요구하면 EC2 교체가 계획될 수 있다.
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
    # Docker Grafana가 IMDS 토큰을 받으려면 홉이 2다. 기본 1이면 컨테이너에서 역할 증명이 끊긴다.
    http_put_response_hop_limit = 2
  }

  tags = merge(local.tags, { Name = "${local.grafana_name}-server" })
  depends_on = [
    aws_iam_role_policy_attachment.grafana_ssm,
    aws_iam_role_policy.grafana_cloudwatch_metrics,
    aws_vpc_endpoint.ssm
  ]

  user_data = templatefile("${path.module}/grafana-user-data.sh.tftpl", {
    compose_yml              = file("${path.module}/../../../../observability-ec2/docker/docker-compose.yml")
    compose_cloudwatch_yml   = file("${path.module}/docker-compose.cloudwatch.yml")
    prometheus_yml           = file("${path.module}/../../../../observability-ec2/docker/prometheus.yml")
    loki_yaml                = file("${path.module}/../../../../observability-ec2/docker/loki-config.yaml")
    grafana_datasources_yaml = var.grafana_datasources_yaml
    grafana_admin_password   = var.grafana_admin_password
  })
  # 이 설치 스크립트는 새 서버가 처음 부팅할 때 쓴다. 스크립트 수정만으로 기존 EC2를 교체하면 위 설정에 따라 루트 디스크도 삭제된다.
  # 그래서 기존 서버에서는 이 두 항목의 변경을 무시한다. 실행 중인 Grafana에 바꾼 설정을 적용하려면 별도로 배포한다.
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

# CloudWatchReadOnlyAccess는 로그 원문까지 계정 전체에서 읽는다. 메트릭만 여기에 두고, 로그는 S3/archive.tf가 EKS·RDS만 연다.
data "aws_iam_policy_document" "grafana_cloudwatch_metrics" {
  statement {
    sid    = "ReadCloudWatchMetrics"
    effect = "Allow"
    actions = [
      "cloudwatch:GetMetricData",
      "cloudwatch:GetMetricStatistics",
      "cloudwatch:ListMetrics",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:DescribeAlarmsForMetric",
      "cloudwatch:DescribeAlarmHistory",
      "cloudwatch:GetInsightRuleReport",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "ReadTagsForMetricDimensions"
    effect = "Allow"
    actions = [
      "ec2:DescribeTags",
      "ec2:DescribeInstances",
      "ec2:DescribeRegions",
      "tag:GetResources",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "grafana_cloudwatch_metrics" {
  name   = "cloudwatch-metrics"
  role   = aws_iam_role.grafana.id
  policy = data.aws_iam_policy_document.grafana_cloudwatch_metrics.json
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
