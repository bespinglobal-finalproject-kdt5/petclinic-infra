# CloudWatch 경보와 알림을 받는 SNS 주제는 같은 리전에 있어야 한다.
# 두 리전에서 같은 규칙을 사용하므로 리전별로 주제와 정책을 한 쌍씩 만든다.
resource "aws_sns_topic" "alerts" {
  for_each          = var.regions
  region            = each.value
  name              = "petclinic-${var.environment}-alerts-${each.key}"
  kms_master_key_id = aws_kms_key.alerts[each.key].arn

  tags = {
    Project     = "petclinic"
    Environment = var.environment
    Component   = "monitoring"
  }
}

resource "aws_sns_topic_policy" "alerts" {
  for_each = var.regions
  region   = each.value
  arn      = aws_sns_topic.alerts[each.key].arn

  # 다른 계정의 경보가 우리 팀에 전달되지 않도록 발신 계정과 경보 ARN을 함께 확인한다.
  # 이 정책은 CloudWatch의 게시만 허용한다. Slack 구독과 RDS 이벤트 전달은 후속 작업이다.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudWatchAlarms"
      Effect    = "Allow"
      Principal = { Service = "cloudwatch.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.alerts[each.key].arn
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:cloudwatch:${each.value}:${var.account_id}:alarm:petclinic-${var.environment}-*" }
      }
    }]
  })
}
