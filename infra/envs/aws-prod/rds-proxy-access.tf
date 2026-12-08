# EKS와 RDS 양쪽 모듈을 연결하는 규칙은 두 모듈을 호출하는 운영 루트에서 관리한다.
resource "aws_vpc_security_group_ingress_rule" "proxy_from_eks" {
  security_group_id            = module.seoul_vpc1.db_proxy_security_group_id
  referenced_security_group_id = module.eks.cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = module.seoul_vpc1.db_connection.port
  to_port                      = module.seoul_vpc1.db_connection.port
  description                  = "PostgreSQL from PetClinic EKS to Proxy"
}
