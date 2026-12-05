# 그림 2번: PostgreSQL → Azure Monitor(지표) / Log Analytics(로그) → Grafana DS.
# 폴더 이름은 요청 경로 auzre-db-logs 를 유지한다. Grafana VM 은 여기서 안 건드린다.

module "azure_db_logs" {
  source              = "./auzre-db-logs"                                     # 자식 모듈
  resource_group_name = data.azurerm_resource_group.this.name                 # FINAL
  location            = data.azurerm_resource_group.this.location             # Korea Central
  postgres_server_id  = azurerm_postgresql_flexible_server.flexible_server.id # 이미 있는 DB
}
