resource "aws_security_group" "build" {
  name        = "${local.build_name}-sg"
  description = "Session Manager build host with outbound web access"
  vpc_id      = var.vpc_id

  ingress {
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = ["0.0.0.0/0"]
  }

  dynamic "egress" {
    for_each = [22, 80, 443, 5432]
    content {
      protocol    = "tcp"
      from_port   = egress.value
      to_port     = egress.value
      cidr_blocks = ["0.0.0.0/0"]
    }
  }

  tags = merge(local.tags, { Name = "${local.build_name}-sg" })
}

resource "aws_iam_role" "build" {
  name = "${local.build_name}-ssm"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
  tags = merge(local.tags, { Name = "${local.build_name}-ssm" })
}

resource "aws_iam_role_policy_attachment" "build_ssm" {
  role       = aws_iam_role.build.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "build" {
  # 빌드 호스트가 시작하기 전에 SSM 권한 연결을 완료한다.
  depends_on = [aws_iam_role_policy_attachment.build_ssm]
  name       = aws_iam_role.build.name
  role       = aws_iam_role.build.name
  tags       = merge(local.tags, { Name = "${local.build_name}-ssm" })
}
