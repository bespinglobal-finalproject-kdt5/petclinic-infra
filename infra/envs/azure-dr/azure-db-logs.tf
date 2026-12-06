# 그림 2번: PostgreSQL → Azure Monitor(지표) / Log Analytics(로그) → Grafana DS.
# 폴더 이름은 요청 경로 auzre-db-logs 를 유지한다.
# 2단계 DS YAML · 3단계 대시보드 JSON 은 이 모듈이 만들고, Grafana VM 적용은 azure-vm.tf 가 넘긴다.

module "azure_db_logs" {
  source              = "./auzre-db-logs"                                     # 자식 모듈
  resource_group_name = data.azurerm_resource_group.this.name                 # FINAL
  location            = data.azurerm_resource_group.this.location             # Korea Central
  postgres_server_id  = azurerm_postgresql_flexible_server.flexible_server.id # 이미 있는 DB
}
