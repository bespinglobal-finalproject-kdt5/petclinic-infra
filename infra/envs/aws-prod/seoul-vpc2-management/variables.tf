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

variable "grafana_datasources_yaml" {
  description = "서울 Grafana CloudWatch DS provisioning YAML. RDS-cloud-log 모듈이 파일을 넘긴다."
  type        = string
}

variable "grafana_dashboard_overview_json" {
  description = "서울 Grafana Overview 대시보드 JSON. RDS-cloud-log 모듈이 파일을 넘긴다."
  type        = string
}
