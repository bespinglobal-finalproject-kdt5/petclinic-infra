# 본체·리스너·백엔드는 콘솔 담당자가 관리한다. 여기서는 기존 게이트웨이를 찾아 로그 전송에만 ID를 쓴다.
# 새 환경에서 아직 게이트웨이를 만들지 않았다면 이름을 null로 두고, 콘솔 생성 후 이름을 넣는다.
data "azurerm_application_gateway" "logs" {
  count = var.log_application_gateway_name == null ? 0 : 1

  name                = var.log_application_gateway_name
  resource_group_name = data.azurerm_resource_group.this.name
}

module "azure_log_collection" {
  source = "./log-collection"

  resource_group_name         = data.azurerm_resource_group.this.name
  location                    = data.azurerm_resource_group.this.location
  log_analytics_workspace_id  = module.azure_db_logs.log_analytics_workspace_id
  service_vm_id               = azurerm_linux_virtual_machine.vm.id
  vpn_gateway_id              = azurerm_virtual_network_gateway.aws.id
  application_gateway_enabled = var.log_application_gateway_name != null
  application_gateway_id      = var.log_application_gateway_name == null ? null : data.azurerm_application_gateway.logs[0].id
}
