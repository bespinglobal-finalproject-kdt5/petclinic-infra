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
  value       = "Grafana Azure Monitor DS uid azure-monitor-pg. 대시보드 JSON 은 git 에 두고 provisioning 한다."
  description = "DS 이름 Azure Monitor 과 대시보드 uid 를 맞춘다."
} # grafana_azure_monitor_note 끝

output "grafana_dashboards_provider_yaml" {
  value       = file("${path.module}/grafana_dashboards.yaml")
  description = "Grafana file provider YAML. 상위가 cloud-init 에 넣는다."
}

output "grafana_dashboard_pg_json" {
  value       = local.grafana_dashboard_pg_json
  description = "cpu_percent · ERROR · duration 패널. apply 가 구독·서버·LAW ID 를 넣는다."
}
