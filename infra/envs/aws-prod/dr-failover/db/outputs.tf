output "function_arn" {
  value = aws_lambda_function.db.arn
}

# [변경]: 기존 독립 상태 머신은 동시 실행 확인용으로만 보존하며 통합 실행 시작점으로 안내하지 않는다.
output "state_machine_arn" {
  value = aws_sfn_state_machine.db.arn
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.lambda.name
}

# [변경]: DB 처리 코드는 그대로 두고 기존 실행 정의를 통합 그래프에서 재사용하도록 공개한다.
output "workflow_definition" {
  value = templatefile("${path.module}/workflow.json.tftpl", { lambda_arn = aws_lambda_function.db.arn })
}
