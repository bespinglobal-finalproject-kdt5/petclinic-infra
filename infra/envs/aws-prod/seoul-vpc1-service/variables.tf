variable "availability_zones" {
  description = "Two distinct operator-confirmed standard AWS AZ names in the provider region, in subnet order."
  type        = list(string)
  nullable    = false
  validation {
    condition = (
      length(var.availability_zones) == 2 && length(distinct(var.availability_zones)) == 2 &&
      alltrue([for az in var.availability_zones : can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+[a-z]$", az))])
    )
    error_message = "Supply exactly two distinct standard AWS availability-zone names."
  }
}

variable "environment" {
  description = "Petclinic environment tag."
  type        = string
  nullable    = false
  validation {
    condition     = contains(["prod", "azure_dr"], var.environment)
    error_message = "Environment must be prod or azure_dr."
  }
}

variable "upgrade_log_group_name" {
  description = "RDS upgrade 내보내기가 사용할 CloudWatch 로그 그룹."
  type        = string
  nullable    = false
}

variable "postgresql_log_group_name" {
  description = "RDS postgresql 로그가 들어가는 CloudWatch Logs 그룹. RDS-cloud-log 모듈이 만든다."
  type        = string
  nullable    = false
}

# 부모와 하위 모듈의 variables.tf에 각각 선언
variable "db_master_password" {
  type      = string
  sensitive = true        # 테라폼 출력에서 값 가림
  default   = "123456789" # 하드코딩시킴
}

variable "azure_dr_nat_public_ip" {
  description = "Static IPv4 address of the Azure DR NAT gateway."
  type        = string
}

variable "restore_snapshot_identifier" {
  description = "Manual RDS snapshot ARN used only when creating a missing DB during recovery."
  type        = string
  default     = null
}

# 운영자가 고른 최종 백업 이름을 받아 RDS에 전달한다. 백업 이름을 바꾸려고 DB 모듈을 편집할 필요가 없다.
variable "rds_deletion_protection" {
  description = "DB 철거 전 일반 apply로 false를 반영한다. 삭제 시 최종 스냅샷은 항상 생성한다."
  type        = bool
  default     = true
  nullable    = false
}

variable "final_snapshot_identifier" { type = string }

# 기존 RDS 수신 규칙에 사용할 빌드 EC2 한 대의 사설 주소다.
variable "build_host_cidr" { type = string }
