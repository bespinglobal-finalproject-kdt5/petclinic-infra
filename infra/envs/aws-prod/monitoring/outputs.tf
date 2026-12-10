# 후속 Slack 연결에서 실제 생성된 주제 ARN을 사용한다. 계정 번호나 주제 이름을 조합하지 않는다.
output "seoul_topic_arn" {
  value = aws_sns_topic.alerts["seoul"].arn
}

output "edge_topic_arn" {
  value = aws_sns_topic.alerts["use1"].arn
}
