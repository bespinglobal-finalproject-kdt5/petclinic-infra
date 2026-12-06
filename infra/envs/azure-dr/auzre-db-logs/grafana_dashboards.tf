# 3단계. Explore 에서 확인한 Azure Monitor 쿼리를 대시보드 JSON 으로 굽는다.
# 웹 Save 만 하면 Grafana VM 교체 때 패널이 사라진다. git JSON 이 다시 깐다.
# 구독·서버 이름·LAW ARM ID 는 apply 결과. GUID 를 JSON 에 손으로 안 적는다.

locals {
  postgres_server_name = element(split("/", var.postgres_server_id), length(split("/", var.postgres_server_id)) - 1)

  grafana_dashboard_pg_json = templatefile("${path.module}/dashboards/pg-azure.json.tftpl", {
    subscription_id       = data.azurerm_client_config.current.subscription_id
    resource_group_name   = var.resource_group_name
    postgres_server_name  = local.postgres_server_name
    workspace_resource_id = azurerm_log_analytics_workspace.pg.id
  })
}
