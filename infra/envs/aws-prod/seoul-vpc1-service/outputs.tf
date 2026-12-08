# 루트가 이 VPC ID를 EKS의 배치 검증, ALB 원본 확인, 관리 VPC 피어링에 전달한다.
output "service_vpc_id" {
  value = aws_vpc.service.id
}

# EKS가 VPC의 app_1, app_2 키를 그대로 사용하도록 이름과 ID를 함께 넘긴다.
output "app_subnet_ids_by_name" {
  description = "App subnet IDs keyed by the service subnet names."
  value       = local.app_subnet_ids_by_name
  depends_on  = [aws_route_table_association.service]
}

# terraform output과 기존 호출자는 AZ 입력 순서의 목록을 사용한다.
output "app_subnet_ids" {
  description = "App subnet IDs in availability_zones order."
  value       = [local.app_subnet_ids_by_name.app_1, local.app_subnet_ids_by_name.app_2]
  depends_on  = [aws_route_table_association.service]
}

# RDS 서브넷 그룹이 사용하는 두 서브넷을 루트에서도 조회할 수 있다.
output "db_subnet_ids" {
  description = "DB subnet IDs in availability_zones order."
  value       = local.db_subnet_ids
}

# NLB가 사용하는 두 퍼블릭 서브넷을 출력한다. 첫 번째 서브넷에는 앱용 NAT도 있다.
output "public_subnet_ids" {
  description = "Public subnet IDs in availability_zones order."
  value       = local.public_subnet_ids
}

# connectivity 모듈이 이 그룹에 EKS와 관리 EC2의 DB 접근 규칙을 추가한다.
output "rds_security_group_id" {
  description = "Security group ID attached to the PetClinic RDS instance."
  value       = aws_security_group.rds.id
}

output "postgresql_log_group_name" {
  value = var.postgresql_log_group_name
}

# Azure Local Network Gateway에 적는 1번 터널 바깥 주소. PSK는 여기 출력하지 않는다.
output "azure_dr_tunnel1_address" {
  value = try(aws_vpn_connection.azure_dr[0].tunnel1_address, null)
}

# RDS를 다시 만들면 접속 주소가 달라질 수 있다. 실제 DB에서 호스트·포트·이름을 읽어 배포 설정에 전달한다.
output "db_connection" {
  value = {
    host = aws_db_instance.petclinic.address
    port = aws_db_instance.petclinic.port
    name = aws_db_instance.petclinic.db_name
  }
}

output "db_master_secret_arn" {
  description = "RDS 관리형 마스터 Secret ARN. 비밀번호 원문은 출력하지 않는다."
  value       = aws_db_instance.petclinic.master_user_secret[0].secret_arn
}

output "db_proxy_name" {
  value = aws_db_proxy.was.name
}

output "db_proxy_endpoint" {
  value = aws_db_proxy.was.endpoint
}

output "db_proxy_security_group_id" {
  value = aws_security_group.rds_proxy.id
}
