# 구독 출발지인 Pet-DR-db-1만 RDS 5432를 열기 위해 추가한다. NLB 규칙은 7번 전까지 남긴다.
resource "aws_vpc_security_group_ingress_rule" "rds_from_azure_flexible_server" {
  security_group_id = aws_security_group.rds.id
  cidr_ipv4         = "10.30.0.32/27"
  description       = "PostgreSQL from the Azure Flexible Server subnet over the VPN"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-rds-from-azure-flexible-server"
  }
}
