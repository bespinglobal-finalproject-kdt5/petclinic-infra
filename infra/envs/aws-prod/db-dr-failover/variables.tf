variable "azure_tenant_id" {
  type        = string
  description = "기존 Azure DR 앱의 테넌트 ID"
}

variable "azure_client_id" {
  type        = string
  description = "기존 Azure DR 앱의 클라이언트 ID"
}

variable "execution_role_arn" {
  type        = string
  description = "기존 Entra 연합 subject를 유지할 DR Lambda 실행 역할 ARN"
}

variable "execution_role_name" {
  type        = string
  description = "추가 DB 전용 정책을 연결할 기존 Lambda 역할 이름"
}

variable "rds_security_group_id" {
  type = string
}

variable "writer_security_group_ids" {
  type = set(string)
}

variable "source_db_host" {
  type = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}
