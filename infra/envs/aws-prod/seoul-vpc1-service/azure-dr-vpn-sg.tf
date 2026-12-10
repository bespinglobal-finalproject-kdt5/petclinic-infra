# 복제용 Azure DB 서브넷과 직접 SQL 확인용 Azure VM에 RDS 5432를 허용한다.
# Azure DB 서브넷의 기존 복제 연결은 유지한다.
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

# Pet-DR-vm에서 기존 VPN을 통해 AWS RDS에 직접 SQL 접속한다. VM 한 대만 허용한다.
resource "aws_vpc_security_group_ingress_rule" "rds_from_azure_dr_vm" {
  security_group_id = aws_security_group.rds.id
  cidr_ipv4         = "10.30.0.4/32"
  description       = "PostgreSQL from the Azure DR VM over the VPN"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432

  tags = {
    project     = "petclinic"
    environment = "prod"
    component   = "database"
    Name        = "petclinic-prod-rds-from-azure-dr-vm"
  }
}
