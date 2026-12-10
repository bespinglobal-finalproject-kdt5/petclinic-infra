# 채널을 만든 뒤 다음 plan도 읽을 수 있게 한다. 채널 목록 조회 API는 리소스 제한을 지원하지 않는다.
resource "aws_iam_policy" "monitoring_plan" {
  name = "petclinic-${var.environment}-monitoring-plan-read"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # 기존 팀 역할에서 DescribeAlarms·DescribeRule 조회가 거부되어 다음 plan이 중단되는 것을 방지한다.
      { Effect = "Allow", Action = ["cloudwatch:DescribeAlarms", "cloudwatch:ListTagsForResource"], Resource = [for region in toset([var.aws_region, "us-east-1"]) : "arn:aws:cloudwatch:${region}:${var.aws_account_id}:alarm:petclinic-${var.environment}-*"] },
      { Effect = "Allow", Action = ["events:DescribeRule", "events:ListTargetsByRule", "events:ListTagsForResource"], Resource = "arn:aws:events:${var.aws_region}:${var.aws_account_id}:rule/petclinic-${var.environment}-*" },
      { Effect = "Allow", Action = "chatbot:DescribeSlackChannelConfigurations", Resource = "*" },
      { Effect = "Allow", Action = "chatbot:ListTagsForResource", Resource = "arn:aws:chatbot::${var.aws_account_id}:chat-configuration/slack-channel/petclinic-${var.environment}-alerts" }
    ]
  })
}
resource "aws_iam_role_policy_attachment" "monitoring_plan" {
  role       = aws_iam_role.plan.name
  policy_arn = aws_iam_policy.monitoring_plan.arn
}
