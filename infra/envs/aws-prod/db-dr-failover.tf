variable "enable_db_dr_failover" {
  type        = bool
  default     = true
  description = "DB DR 배포를 활성화한다. ZIP 빌드가 필요하며 실제 전환 실행은 별도다."
}

variable "db_dr_source_workload_user" {
  type = string
  # [변경] : 관리자 계정 차단을 방지하고 실제 WAS 전용 계정만 사용한다.
  default     = "petclinic_app"
  description = "앞단이 DB DR에 전달할 현재 AWS WAS 업무 접속 계정"
  validation {
    condition     = var.db_dr_source_workload_user == "petclinic_app"
    error_message = "DB 차단 대상은 전용 계정 petclinic_app만 허용합니다."
  }
}

module "db_dr_failover" {
  count  = var.enable_db_dr_failover ? 1 : 0
  source = "./db-dr-failover"

  providers = { aws = aws.us_east_1 }

  azure_tenant_id     = var.azure_tenant_id
  azure_client_id     = var.azure_client_id
  execution_role_arn  = module.dr_activation.execution_role_arn
  execution_role_name = module.dr_activation.execution_role_name
  source_db_host      = module.seoul_vpc1.db_connection.host
}

output "db_dr_failover" {
  value = var.enable_db_dr_failover ? {
    function_arn          = module.db_dr_failover[0].function_arn
    state_machine_arn     = module.db_dr_failover[0].state_machine_arn
    log_group_name        = module.db_dr_failover[0].log_group_name
    approval_function_arn = module.db_dr_failover[0].approval_function_arn
  } : null
}

# [변경] : 별도 네 단계 수동 스크립트용 SG 출력은 보존하며 DB Lambda에는 전달하지 않는다.
output "db_dr_network" {
  value = {
    account_id              = var.aws_account_id
    region                  = var.aws_region
    rds_security_group_id   = module.seoul_vpc1.rds_security_group_id
    eks_security_group_id   = module.eks.cluster_security_group_id
    proxy_security_group_id = module.seoul_vpc1.rds_proxy_security_group_id
  }
}
