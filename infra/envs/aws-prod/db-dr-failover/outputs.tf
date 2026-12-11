output "function_arn" {
  value = aws_lambda_function.db.arn
}

output "state_machine_arn" {
  value = aws_sfn_state_machine.db.arn
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.lambda.name
}

output "approval_function_arn" {
  value = aws_lambda_function.approval.arn
}
