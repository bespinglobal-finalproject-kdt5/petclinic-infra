output "log_analytics_workspace_id" {           # Terraform 리소스 ID. 진단 설정이 이미 씀
  value = azurerm_log_analytics_workspace.pg.id # /subscriptions/.../workspaces/...
}                                               # log_analytics_workspace_id 끝

output "log_analytics_customer_id" {                            # Grafana Log Analytics DS 의 Workspace ID
  value       = azurerm_log_analytics_workspace.pg.workspace_id # GUID. 포털 개요의 작업 영역 ID
  description = "Grafana Log Analytics 데이터 소스에 넣는 고객 ID."
} # log_analytics_customer_id 끝

output "grafana_datasources_yaml" { # cloud-init 이 VM 에 쓸 provisioning 파일
  value       = local.grafana_datasources_yaml
  description = "Grafana Azure Monitor DS YAML. 상위가 grafana 모듈에 넘긴다."
} # grafana_datasources_yaml 끝

output "grafana_azure_monitor_note" { # 한 플러그인이 메트릭과 Logs(KQL) 를 같이 본다
  value       = "Grafana Azure Monitor DS: MSI + 구독 + logAnalyticsDefaultWorkspace GUID. 패널은 3단계."
  description = "2단계 안내. 웹에 GUID 를 손박지 않음."
} # grafana_azure_monitor_note 끝
