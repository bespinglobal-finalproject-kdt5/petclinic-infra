resource "aws_security_group" "rds_proxy" {
  name        = "petclinic-prod-rds-proxy-sg"
  description = "PetClinic PostgreSQL Proxy"
  vpc_id      = aws_vpc.service.id
  tags        = local.tags
}

resource "aws_vpc_security_group_egress_rule" "proxy_to_rds" {
  security_group_id            = aws_security_group.rds_proxy.id
  referenced_security_group_id = aws_security_group.rds.id
  ip_protocol                  = "tcp"
  from_port                    = aws_db_instance.petclinic.port
  to_port                      = aws_db_instance.petclinic.port
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_proxy" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.rds_proxy.id
  ip_protocol                  = "tcp"
  from_port                    = aws_db_instance.petclinic.port
  to_port                      = aws_db_instance.petclinic.port
}
