variable "enable_db_dr_failover" {
  type        = bool
  default     = true
  description = "DB DR 배포를 활성화한다. ZIP 빌드가 필요하며 실제 전환 실행은 별도다."
}

module "db_dr_failover" {
  count  = var.enable_db_dr_failover ? 1 : 0
  source = "./db-dr-failover"

  providers = { aws = aws.us_east_1 }

  azure_tenant_id           = var.azure_tenant_id
  azure_client_id           = var.azure_client_id
  execution_role_arn        = module.dr_activation.execution_role_arn
  execution_role_name       = module.dr_activation.execution_role_name
  rds_security_group_id     = module.seoul_vpc1.rds_security_group_id
  writer_security_group_ids = [module.eks.cluster_security_group_id, module.seoul_vpc1.rds_proxy_security_group_id]
  source_db_host            = module.seoul_vpc1.db_connection.host
}

output "db_dr_failover" {
  value = var.enable_db_dr_failover ? {
    function_arn      = module.db_dr_failover[0].function_arn
    state_machine_arn = module.db_dr_failover[0].state_machine_arn
    log_group_name    = module.db_dr_failover[0].log_group_name
  } : null
}

# 네 단계 운영 스크립트도 Lambda와 동일한 현재 리소스에서 차단 대상을 읽는다.
output "db_dr_network" {
  value = {
    account_id              = var.aws_account_id
    region                  = var.aws_region
    rds_security_group_id   = module.seoul_vpc1.rds_security_group_id
    eks_security_group_id   = module.eks.cluster_security_group_id
    proxy_security_group_id = module.seoul_vpc1.rds_proxy_security_group_id
  }
}
