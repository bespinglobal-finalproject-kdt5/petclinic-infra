# Proxy 전용 Role. WAS의 IRSA Role은 eks/was-proxy-iam.tf에서 정의한다.

locals {
  was_proxy_db_user = "petclinic_app"
}

# 자격증명의 보관 위치만 만든다. DB 담당자가 실제 값을 등록하므로 비밀번호가 state에 들어가지 않는다.
resource "aws_secretsmanager_secret" "was_proxy_app" {
  name = var.was_proxy_secret_name
  tags = local.tags
}

resource "aws_iam_role" "rds_proxy" {
  # 팀원 plan 역할이 생성 후에도 이 역할과 인라인 정책을 조회할 수 있는 이름을 사용한다.
  name = "${local.name_prefix}-rds-proxy"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "rds.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "rds_proxy_secret" {
  name = "rds-proxy-role-policy"
  role = aws_iam_role.rds_proxy.id

  policy = jsonencode({
    Version = "2012-10-17"
    # 같은 계정의 Secrets Manager 기본 키를 사용하므로 이 Secret의 값 읽기만 허용한다.
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.was_proxy_app.arn
    }]
  })
}
