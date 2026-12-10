variable "alarm_slack_channel" {
  description = "워크스페이스를 승인한 환경만 Slack 채널을 연결한다."
  type        = object({ workspace_id = string, channel_id = string })
  default     = null
}
# Slack은 알림만 받는다. 채널에서 AWS 명령을 실행할 권한을 열지 않는다.
resource "aws_iam_role" "slack" {
  count = var.alarm_slack_channel == null ? 0 : 1
  name  = "petclinic-${var.environment}-alarm-channel"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "chatbot.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

# 채널 명령 차단과 알림 표시 권한은 별개다. Amazon Q가 경보 그래프를 만들 때
# CloudWatch 조회가 필요하지만 EC2·DB 변경이나 Secret 원문 읽기는 필요하지 않다.
resource "aws_iam_role_policy" "slack_notifications" {
  count = var.alarm_slack_channel == null ? 0 : 1
  name  = "petclinic-${var.environment}-alarm-notifications"
  role  = aws_iam_role.slack[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # 이 지표 조회 API들은 개별 자원 ARN으로 권한을 제한할 수 없다.
        Effect   = "Allow"
        Action   = ["cloudwatch:GetMetricData", "cloudwatch:GetMetricStatistics", "cloudwatch:GetMetricWidgetImage", "cloudwatch:ListMetrics"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms", "cloudwatch:DescribeAlarmHistory", "cloudwatch:ListTagsForResource"]
        Resource = [for region in values(var.regions) : "arn:aws:cloudwatch:${region}:${var.account_id}:alarm:petclinic-${var.environment}-*"]
      }
    ]
  })
}

resource "aws_iam_policy" "notification_only" {
  count = var.alarm_slack_channel == null ? 0 : 1
  name  = "petclinic-${var.environment}-alarm-channel-deny-commands"
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Deny", Action = "*", Resource = "*" }]
  })
}

resource "aws_chatbot_slack_channel_configuration" "alerts" {
  count                       = var.alarm_slack_channel == null ? 0 : 1
  configuration_name          = "petclinic-${var.environment}-alerts"
  slack_team_id               = var.alarm_slack_channel.workspace_id
  slack_channel_id            = var.alarm_slack_channel.channel_id
  iam_role_arn                = aws_iam_role.slack[0].arn
  guardrail_policy_arns       = [aws_iam_policy.notification_only[0].arn]
  sns_topic_arns              = [aws_sns_topic.alerts["seoul"].arn, aws_sns_topic.alerts["use1"].arn]
  user_authorization_required = true
  logging_level               = "ERROR"
  depends_on                  = [aws_iam_role_policy.slack_notifications]
}
