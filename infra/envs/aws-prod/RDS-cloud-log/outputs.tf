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

output "rds_proxy_cloudwatch_metrics" {
  description = "RDS Proxy db-proxy가 AWS/RDS에 넣는 메트릭. 디멘션은 ProxyName이다."
  value       = local.rds_proxy_cloudwatch_metrics
}

output "grafana_datasources_yaml" {
  description = "서울 Grafana가 CloudWatch를 IAM으로 읽게 하는 provisioning YAML."
  value       = file("${path.module}/grafana_datasources.yaml")
}

output "grafana_cloudwatch_rows" {
  description = "12월 7일 표 8행. Explore에서 이 이름·리전으로 확인한다."
  value       = local.grafana_cloudwatch_rows
}

output "rds_proxy_grafana_rows" {
  description = "RDS Proxy 메트릭 5개. Explore에서 ProxyName 디멘션으로 확인한다."
  value       = local.rds_proxy_grafana_rows
}
