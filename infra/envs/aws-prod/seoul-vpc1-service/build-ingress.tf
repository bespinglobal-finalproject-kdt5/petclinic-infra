resource "aws_vpc_security_group_ingress_rule" "rds" {
  description = "Allow PostgreSQL from the PetClinic build server private IP"

  security_group_id = local.build_db_security_group
  # 기존 5432 수신 규칙이 재생성 전 빌드 IP를 계속 허용하지 않도록 현재 EC2의 /32를 사용한다.
  cidr_ipv4   = local.build_host_cidr
  ip_protocol = "tcp"
  from_port   = 5432
  to_port     = 5432

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-rds-ingress"
  }
}
