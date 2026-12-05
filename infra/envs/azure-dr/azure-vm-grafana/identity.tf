# 2단계. Grafana MSI 가 플랫폼 메트릭과 LAW 를 읽게 한다. YAML 의 azureAuthType: msi 짝.
# 구독 전체 Reader 는 주지 않는다. RG 와 이 창고만.

resource "azurerm_role_assignment" "grafana_monitor" {                               # cpu_percent 등 Azure Monitor
  scope                = var.resource_group_id                                       # FINAL
  role_definition_name = "Monitoring Reader"                                         # 메트릭 읽기
  principal_id         = azurerm_linux_virtual_machine.this.identity[0].principal_id # VM 시스템 할당 ID
}

resource "azurerm_role_assignment" "grafana_logs" {     # PGSQLServerLogs KQL
  scope                = var.log_analytics_workspace_id # law-petclinic-dr-pg
  role_definition_name = "Log Analytics Reader"         # 창고 조회
  principal_id         = azurerm_linux_virtual_machine.this.identity[0].principal_id
}
