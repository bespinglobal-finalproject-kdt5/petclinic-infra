output "db_proxy_name" {
  value = aws_db_proxy.was.name
}

output "db_proxy_endpoint" {
  value = aws_db_proxy.was.endpoint
}

output "db_proxy_security_group_id" {
  value = aws_security_group.rds_proxy.id
}

# [추가] AWS IAM DB 정책은 이름 대신 Proxy ARN 끝의 prx-... ID를 사용한다.
output "db_proxy_resource_id" {
  value = element(reverse(split(":", aws_db_proxy.was.arn)), 0)
}

# [추가] IAM 정책과 SSM이 같은 DB 사용자 이름을 사용한다.
output "db_proxy_username" {
  value = local.was_proxy_db_user
}