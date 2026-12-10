# bootstrap에서 만든 팀 역할을 조회한다. 서비스 plan에서 키 설정을 읽을 때 사용한다.
data "aws_iam_role" "team_plan" {
  name = "petclinic-team-terraform-plan"
}

# SNS가 저장하는 경보 본문을 보호한다. CloudWatch 게시 권한을 직접 지정할 수 있도록
# 주제와 같은 리전에 고객 관리형 키를 한 개씩 만든다.
resource "aws_kms_key" "alerts" {
  for_each                = var.regions
  region                  = each.value
  description             = "PetClinic ${var.environment} SNS alerts (${each.key})"
  enable_key_rotation     = true
  deletion_window_in_days = 7

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # 이 키를 관리할 수 있는 사람은 기존 계정 IAM 권한으로 결정한다.
        Sid       = "EnableAccountIAM"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${var.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        # SNS에 게시할 권한만 있으면 암호화된 주제에서 발송이 실패할 수 있다.
        Sid       = "AllowCloudWatchAlarms"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = ["kms:GenerateDataKey*", "kms:Decrypt"]
        Resource  = "*"
        Condition = {
          StringEquals = { "aws:SourceAccount" = var.account_id }
          ArnLike      = { "aws:SourceArn" = "arn:aws:cloudwatch:${each.value}:${var.account_id}:alarm:petclinic-${var.environment}-*" }
        }
      },
      {
        # 생성 후 다음 plan에서 키와 정책을 다시 읽어야 한다. 팀에 복호화 권한은 주지 않는다.
        Sid       = "AllowTeamPlanToReadKeySettings"
        Effect    = "Allow"
        Principal = { AWS = data.aws_iam_role.team_plan.arn }
        Action    = ["kms:DescribeKey", "kms:GetKeyPolicy", "kms:GetKeyRotationStatus", "kms:ListResourceTags"]
        Resource  = "*"
      }
    ]
  })

  tags = {
    Project     = "petclinic"
    Environment = var.environment
    Component   = "monitoring"
  }
}
