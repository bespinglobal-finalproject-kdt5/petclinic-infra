variable "db_instance_identifier" {
  description = "CloudWatch로 로그와 기본 메트릭을 보내는 RDS 인스턴스 이름."
  type        = string
  nullable    = false
  validation {
    condition     = length(var.db_instance_identifier) > 0
    error_message = "DB instance identifier is required."
  }
}

variable "db_proxy_name" {
  description = "Grafana가 RDS Proxy 메트릭을 읽을 ProxyName. seoul-vpc1-service/rds-proxy.tf의 aws_db_proxy.was.name과 같아야 한다."
  type        = string
  nullable    = false
  validation {
    condition     = length(var.db_proxy_name) > 0
    error_message = "DB proxy name is required."
  }
}
