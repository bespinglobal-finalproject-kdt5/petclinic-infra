# 기존 RDS 수신 규칙에 사용할 빌드 EC2 한 대의 사설 주소다.
variable "build_host_cidr" { type = string }

locals {
  build_db_security_group = aws_security_group.rds.id
  build_host_cidr         = var.build_host_cidr
}
