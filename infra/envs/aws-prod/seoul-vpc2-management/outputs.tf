output "management_vpc_id" {
  value = aws_vpc.management.id
}

output "management_subnet_id" {
  value = aws_subnet.management.id
}

output "management_public_subnet_id" {
  value      = aws_subnet.management_public.id
  depends_on = [aws_route_table_association.management_public]
}

output "build_instance_id" {
  value = module.server.build_instance_id
}

output "build_role_name" {
  value = module.server.build_role_name
}

output "management_instance_id" {
  value = module.server.management_instance_id
}
output "grafana_instance_id" {
  value = module.server.grafana_instance_id
}

output "grafana_role_name" {
  value = module.server.grafana_role_name
}
output "management_role_name" {
  value = module.server.management_role_name
}
output "management_role_arn" {
  value = module.server.management_role_arn
}
output "management_security_group_id" {
  value = module.server.management_security_group_id
}
output "management_private_ip" {
  value = module.server.management_private_ip
}
output "management_nat_public_ip" {
  value = aws_eip.management_nat.public_ip
}

# 루트에서 DB 접근 규칙을 만들 수 있도록 하위 server 모듈이 알려 준 현재 빌드 IP를 전달한다.
output "build_private_ip" { value = module.server.build_private_ip }

# 루트의 terraform output에서도 서버의 실제 접속 주소를 확인할 수 있게 전달한다.
output "grafana_private_ip" { value = module.server.grafana_private_ip }

output "nat_gateway_id" {
  value = aws_nat_gateway.management.id
}
