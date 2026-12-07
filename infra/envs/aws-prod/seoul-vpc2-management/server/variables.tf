variable "vpc_id" {
  type = string
}

variable "ubuntu_ami_id" {
  type = string
}

variable "build_subnet_id" {
  description = "Public subnet for the build host."
  type        = string
}

variable "management_subnet_id" {
  description = "Private subnet for the management host and SSM endpoints."
  type        = string
}

# 고정 주소가 필요한 운영 서버와 AWS가 주소를 골라도 되는 새 서버를 같은 코드로 만들 수 있게 한다.
variable "grafana_private_ip" {
  description = "Primary private IPv4 address for Grafana in the management subnet."
  type        = string
  default     = null
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "grafana_datasources_yaml" {
  description = "서울 Grafana CloudWatch DS provisioning YAML. RDS-cloud-log 모듈이 파일을 넘긴다."
  type        = string
}

variable "grafana_dashboard_overview_json" {
  description = "서울 Grafana Overview 대시보드 JSON. RDS-cloud-log 모듈이 파일을 넘긴다."
  type        = string
}
