output "postgresql_log_group_name" {
  description = "RDS postgresql 내보내기가 쓰는 CloudWatch Logs 그룹."
  value       = aws_cloudwatch_log_group.postgresql.name
}

output "upgrade_log_group_name" {
  description = "RDS upgrade 내보내기가 쓰는 CloudWatch Logs 그룹."
  value       = aws_cloudwatch_log_group.upgrade.name
}

output "existing_postgresql_log_group_names" {
  description = "이미 있는 정확한 postgresql 로그 그룹. 루트 import가 이 집합만 인수한다."
  value       = setintersection(data.aws_cloudwatch_log_groups.postgresql.log_group_names, [local.postgresql_log_group_name])
}

output "existing_upgrade_log_group_names" {
  description = "이미 있는 정확한 upgrade 로그 그룹. 루트 import가 이 집합만 인수한다."
  value       = setintersection(data.aws_cloudwatch_log_groups.upgrade.log_group_names, [local.upgrade_log_group_name])
}

output "cloudwatch_namespace" {
  description = "기본 메트릭이 들어가는 CloudWatch 네임스페이스."
  value       = "AWS/RDS"
}

output "cloudwatch_dimension_name" {
  value = "DBInstanceIdentifier"
}

output "cloudwatch_metrics" {
  description = "이번 패널이 읽는 메트릭. 통계와 단위는 콘솔 이름 기준이다."
  value       = local.cloudwatch_metrics
}
