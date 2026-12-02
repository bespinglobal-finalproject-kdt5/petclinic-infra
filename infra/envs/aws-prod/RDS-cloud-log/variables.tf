variable "db_instance_identifier" {
  description = "CloudWatch로 로그와 기본 메트릭을 보내는 RDS 인스턴스 이름."
  type        = string
  nullable    = false
  validation {
    condition     = length(var.db_instance_identifier) > 0
    error_message = "DB instance identifier is required."
  }
}
