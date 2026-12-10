# RDS 전환과 EC2 정지는 연속 지표가 없는 시점에도 AWS가 내보내는 사건이다.
locals {
  events = {
    rds-start    = { pattern = jsonencode({ source = ["aws.rds"], "detail-type" = ["RDS DB Instance Event"], detail = { SourceIdentifier = [var.db_id], EventID = ["RDS-EVENT-0013"] } }), message = "RDS 전환 시작. WAS 재접속과 진료 API를 확인하세요." }
    rds-finish   = { pattern = jsonencode({ source = ["aws.rds"], "detail-type" = ["RDS DB Instance Event"], detail = { SourceIdentifier = [var.db_id], EventID = ["RDS-EVENT-0049"] } }), message = "RDS 전환 완료. Azure에 시험 기록이 반영되는지는 별도로 확인하세요." }
    grafana-stop = { pattern = jsonencode({ source = ["aws.ec2"], "detail-type" = ["EC2 Instance State-change Notification"], detail = { "instance-id" = [var.grafana_id], state = ["stopped", "terminated"] } }), message = "Grafana EC2가 중지 또는 종료되었습니다. 점검 일정과 관제 수신 상태를 확인하세요." }
  }
}
resource "aws_cloudwatch_event_rule" "alarm" {
  for_each      = local.events
  name          = "petclinic-${var.environment}-${each.key}"
  event_pattern = each.value.pattern
}

resource "aws_iam_role" "event_to_topic" {
  name = "petclinic-${var.environment}-alarm-event-publisher"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Principal = { Service = "events.amazonaws.com" }, Action = "sts:AssumeRole",
      Condition = { ArnEquals = { "aws:SourceArn" = [for rule in aws_cloudwatch_event_rule.alarm : rule.arn] } }
    }]
  })
}
resource "aws_iam_role_policy" "event_to_topic" {
  role = aws_iam_role.event_to_topic.id
  name = "publish-seoul-only"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "sns:Publish", Resource = aws_sns_topic.alerts["seoul"].arn },
      { Effect = "Allow", Action = ["kms:GenerateDataKey", "kms:Decrypt"], Resource = aws_kms_key.alerts["seoul"].arn }
    ]
  })
}
resource "aws_cloudwatch_event_target" "alarm" {
  for_each  = local.events
  rule      = aws_cloudwatch_event_rule.alarm[each.key].name
  target_id = "slack-notification"
  arn       = aws_sns_topic.alerts["seoul"].arn
  role_arn  = aws_iam_role.event_to_topic.arn
  # Amazon Q가 인식하는 사용자 지정 알림 형식. 원본 이벤트나 운영 데이터는 보내지 않는다.
  input      = jsonencode({ version = "1.0", source = "custom", content = { title = "PetClinic ${var.environment} · ${each.key}", description = each.value.message } })
  depends_on = [aws_iam_role_policy.event_to_topic]
}
