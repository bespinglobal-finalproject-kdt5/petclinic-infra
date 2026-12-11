# [변경] : 기존 앞단·DB 모듈은 보존하고 콘솔용 전체 자동화만 별도 모듈로 연결한다.
variable "enable_dr_orchestration" {
  type        = bool
  default     = false
  description = "전체 DR 자동화 배포. 기존 DB 기능은 변경하지 않으며 별도 검토 후 활성화한다."
}
module "dr_orchestration" {
  count           = var.enable_dr_orchestration && var.enable_db_dr_failover ? 1 : 0
  source          = "./dr-orchestration"
  providers       = { aws = aws.us_east_1 }
  activation_arn  = module.dr_activation.state_machine_arn
  db_arn          = module.db_dr_failover[0].state_machine_arn
  azure_role_arn  = module.dr_activation.execution_role_arn
  azure_role_name = module.dr_activation.execution_role_name
  azure_tenant_id = var.azure_tenant_id
  azure_client_id = var.azure_client_id
  zone_id         = module.cloudfront.public_zone_id
  domain          = var.domain
}
output "dr_orchestration" {
  value = try(module.dr_orchestration[0].console_functions, null)
}
