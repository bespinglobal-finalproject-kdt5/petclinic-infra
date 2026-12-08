# Proxy 전용 Role. WAS의 IRSA Role은 eks/was-proxy-iam.tf에서 정의한다.

locals {
  was_proxy_db_user = "petclinic_app"
}

# [추가] 사전에 생성한 Secret의 ARN과 KMS 메타데이터만 읽는다.
data "aws_secretsmanager_secret" "was_proxy_app" {
  name = "petclinic/prod/db/app"
}

# 현재 AWS 리전 조회
data "aws_region" "rds_proxy" {}

# [변경] WAS 전용 Secret의 암호화 키를 조회한다.
# AWS 관리형 키를 사용한 Secret은 KmsKeyId가 생략되므로 기본 별칭을 쓴다.
data "aws_kms_key" "rds_proxy_secret" {
  key_id = coalesce(data.aws_secretsmanager_secret.was_proxy_app.kms_key_id, "alias/aws/secretsmanager")
}

resource "aws_iam_role" "rds_proxy" {
  name = "rds-proxy-role"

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
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = data.aws_secretsmanager_secret.was_proxy_app.arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = data.aws_kms_key.rds_proxy_secret.arn
        Condition = {
          StringEquals = {
            "kms:ViaService"                  = format("secretsmanager.%s.amazonaws.com", data.aws_region.rds_proxy.region)
            "kms:EncryptionContext:SecretARN" = data.aws_secretsmanager_secret.was_proxy_app.arn
          }
        }
      }
    ]
  })
}