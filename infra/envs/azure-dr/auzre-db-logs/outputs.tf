output "log_analytics_workspace_id" {           # Terraform 리소스 ID. 진단 설정이 이미 씀
  value = azurerm_log_analytics_workspace.pg.id # /subscriptions/.../workspaces/...
}                                               # log_analytics_workspace_id 끝

output "log_analytics_customer_id" {                            # Grafana Log Analytics DS 의 Workspace ID
  value       = azurerm_log_analytics_workspace.pg.workspace_id # GUID. 포털 개요의 작업 영역 ID
  description = "Grafana Log Analytics 데이터 소스에 넣는 고객 ID."
} # log_analytics_customer_id 끝

output "grafana_azure_monitor_note" { # 지표 DS 는 워크스페이스가 아니라 구독·리소스
  value       = "Grafana Azure Monitor DS: 구독 + Flexible Server. Log Analytics DS: customer_id. 이 모듈은 Grafana 플러그인 설정을 쓰지 않음."
  description = "다음 작업. Grafana VM 에 Azure 데이터 소스를 붙일 때 읽는다."
} # grafana_azure_monitor_note 끝
