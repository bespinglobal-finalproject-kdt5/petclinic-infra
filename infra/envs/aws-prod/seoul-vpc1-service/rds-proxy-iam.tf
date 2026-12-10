# Proxy 전용 Role. WAS의 IRSA Role은 eks/was-proxy-iam.tf에서 정의한다.

locals {
  was_proxy_db_user = "petclinic_app"
}

# Secret 보관 항목은 rds-credential-secrets.tf에서 관리하고, Proxy는 app 항목만 읽는다.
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

# Proxy가 app Secret을 읽는 IAM 권한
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
