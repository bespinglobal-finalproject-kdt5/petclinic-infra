resource "azurerm_monitor_diagnostic_setting" "appgw" {
  count = var.application_gateway_enabled ? 1 : 0

  name                           = "petclinic-appgw-to-law"
  target_resource_id             = var.application_gateway_id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  # Azure로 전환한 뒤 502가 나면 요청 경로·응답 코드·백엔드를 AGWAccessLogs에서 확인한다.
  # 현재 Standard_v2는 WAF를 쓰지 않으므로 WAF 검사 로그를 켰다고 표시하지 않는다.
  enabled_log {
    category = "ApplicationGatewayAccessLog"
  }
}

resource "azurerm_monitor_diagnostic_setting" "vpn" {
  name                       = "petclinic-vpn-to-law"
  target_resource_id         = var.vpn_gateway_id
  log_analytics_workspace_id = var.log_analytics_workspace_id

  # 복제 중단 시 DB 오류와 네트워크 끊김을 구분한다. VPN 로그는 AzureDiagnostics에서 조회한다.
  enabled_log {
    category = "GatewayDiagnosticLog"
  }

  enabled_log {
    category = "TunnelDiagnosticLog"
  }

  # 터널이 끊긴 이유가 공유 키·암호화 협상 문제인지 확인한다.
  enabled_log {
    category = "IKEDiagnosticLog"
  }
}
