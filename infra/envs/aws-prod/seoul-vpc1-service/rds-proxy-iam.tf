# Proxy의 AWS IAM 권한 => Secrets Manager에서 인증정보를 읽을 수 있는가?

# 현재 AWS 리전 조회
data "aws_region" "rds_proxy" {}

# Secret을 암호화하는 기존 KMS 키 정보 조회
data "aws_kms_key" "rds_proxy_secret" {
  key_id = aws_db_instance.petclinic.master_user_secret[0].kms_key_id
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
        Action   = ["secretsmanager:GetSecretValue"] # db 사용자 이름, pw 읽기
        Resource = aws_db_instance.petclinic.master_user_secret[0].secret_arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"] # 암호화된 인증번호 복호화에 필요한 권한
        Resource = data.aws_kms_key.rds_proxy_secret.arn
        Condition = {
          StringEquals = {
            "kms:ViaService" = format("secretsmanager.%s.amazonaws.com", data.aws_region.rds_proxy.region)
            # 리전 값을 읽는 속성 이름을 최신 방식으로 바꿈!
          }
        }
      }
    ]
  })
}
