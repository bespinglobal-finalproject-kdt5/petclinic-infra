variable "availability_zone" {
  description = "Seoul availability zone for both management subnets."
  type        = string
  nullable    = false
}

# 루트에서 받은 Grafana 주소를 서버 모듈로 넘긴다. 운영 IP를 이 모듈에 다시 적지 않아도 된다.
variable "grafana_private_ip" {
  description = "Primary private IPv4 address for Grafana in the management subnet."
  type        = string
  default     = null
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

# DB가 두 서브넷 중 어느 쪽에 있든 도달해야 한다. 서비스 VPC가 정한 두 주소 범위를 아래 경로의 목적지로 받는다.
variable "db_1_cidr" {
  type = string
}

variable "db_2_cidr" {
  type = string
}
