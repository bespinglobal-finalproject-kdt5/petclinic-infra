# 운영 PostgreSQL RDS에 붙는 보안 그룹
resource "aws_security_group" "rds" {
  name        = "petclinic-prod-postgresql-rds-sg"
  description = "Security group for PetClinic PostgreSQL RDS"
  vpc_id      = aws_vpc.service.id

  # The old group must stay attached until RDS switches to the replacement.
  lifecycle { create_before_destroy = true }

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-postgresql-rds-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "rds" {
  description = "Allow PostgreSQL from the PetClinic build server private IP"

  security_group_id = aws_security_group.rds.id
  # 예전 IP를 남겨 두면 새 빌드 서버의 DB 연결이 거부된다. 이 규칙은 현재 빌드 서버 한 대(/32)에 5432 포트를 열어 준다.
  cidr_ipv4   = var.build_host_cidr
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
