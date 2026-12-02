output "build_instance_id" {
  value = aws_instance.build.id
}

output "build_role_name" {
  value = aws_iam_role.build.name
}

output "management_instance_id" {
  value = aws_instance.management.id
}

output "management_role_name" {
  value = aws_iam_role.management.name
}

output "management_role_arn" {
  value = aws_iam_role.management.arn
}

output "management_security_group_id" {
  value = aws_security_group.management.id
}

output "management_private_ip" {
  value = aws_instance.management.private_ip
}

output "grafana_instance_id" {
  value = aws_instance.grafana.id
}

output "grafana_role_name" {
  value = aws_iam_role.grafana.name
}

# AWS가 빌드 EC2에 할당한 주소를 읽는다. 서버가 바뀌면 DB 접근 규칙도 새 주소를 받을 수 있다.
output "build_private_ip" { value = aws_instance.build.private_ip }

# Grafana 주소를 AWS가 자동으로 정한 경우에도 실제 접속할 IP를 확인할 수 있다.
output "grafana_private_ip" { value = aws_instance.grafana.private_ip }
