# 본체와 리스너는 콘솔에서 관리한다. 새 환경에서 본체가 아직 없으면 이름을 null로 둔다.
data "azurerm_application_gateway" "logs" {
  count = var.log_application_gateway_name == null ? 0 : 1

  name                = var.log_application_gateway_name
  resource_group_name = data.azurerm_resource_group.this.name
}

resource "azurerm_monitor_diagnostic_setting" "appgw" {
  count = length(data.azurerm_application_gateway.logs)

  name                           = "petclinic-appgw-to-law"
  target_resource_id             = data.azurerm_application_gateway.logs[count.index].id
  log_analytics_workspace_id     = module.azure_db_logs.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  # 전환 후 HTTP 오류와 백엔드 응답을 AGWAccessLogs에서 비교한다.
  enabled_log {
    category = "ApplicationGatewayAccessLog"
  }
}

resource "azurerm_monitor_diagnostic_setting" "vpn" {
  name                       = "petclinic-vpn-to-law"
  target_resource_id         = azurerm_virtual_network_gateway.aws.id
  log_analytics_workspace_id = module.azure_db_logs.log_analytics_workspace_id

  # AzureDiagnostics에서 DB 복제 실패 시각과 터널 상태 및 협상 기록을 대조한다.
  enabled_log {
    category = "GatewayDiagnosticLog"
  }

  enabled_log {
    category = "TunnelDiagnosticLog"
  }

  enabled_log {
    category = "IKEDiagnosticLog"
  }
}
