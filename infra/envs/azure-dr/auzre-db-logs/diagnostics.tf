# 그림 2번 위칸. Flexible Server 지표는 Azure Monitor 에 남고,
# 로그 카테고리는 아래 워크스페이스로 보낸다. Grafana Azure Monitor DS 가 지표를 본다.

resource "azurerm_monitor_diagnostic_setting" "pg" {                     # 서버 한 대당 진단 설정 하나
  name                           = "pg-to-law"                           # 포털 Diagnostic settings 이름
  target_resource_id             = var.postgres_server_id                # sample-kc-dev-db-1
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.pg.id # 로그 목적지
  log_analytics_destination_type = "Dedicated"                           # AzureDiagnostics 덤프 대신 전용 테이블

  enabled_log {                 # 표: postgresql.log 에러 / 1초 슬로우 / deadlock
    category = "PostgreSQLLogs" # Flexible Server 로그 카테고리 이름. Azure 고정값
  }                             # enabled_log 끝

  enabled_metric {          # 표: cpu_percent · 접속 · 용량 · I/O
    category = "AllMetrics" # cpu_percent, storage_percent, io 를 한 번에 켬
  }                         # enabled_metric 끝
}                           # diagnostic_setting 끝
