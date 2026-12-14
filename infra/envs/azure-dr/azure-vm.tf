module "grafana_vm" {
  source                           = "./azure-vm-grafana"
  resource_group_name              = data.azurerm_resource_group.this.name
  location                         = data.azurerm_resource_group.this.location
  zone                             = var.zone
  subnet_id                        = azurerm_subnet.private.id
  my_ip                            = var.my_ip
  viewer_ip                        = var.grafana_viewer_ip
  public_web_access                = var.grafana_public_until == null ? false : timecmp(plantimestamp(), var.grafana_public_until) < 0
  appgw_resource_id                = var.log_application_gateway_name == null ? "" : data.azurerm_application_gateway.logs[0].id
  vpn_resource_id                  = azurerm_virtual_network_gateway.aws.id
  admin_username                   = var.vm_admin_username
  ssh_public_key                   = var.vm_ssh_public_key
  resource_group_id                = data.azurerm_resource_group.this.id                   # Monitoring Reader 범위
  log_analytics_workspace_id       = module.azure_db_logs.log_analytics_workspace_id       # Log Analytics Reader 범위
  grafana_datasources_yaml         = module.azure_db_logs.grafana_datasources_yaml         # apply 가 구운 DS YAML
  grafana_dashboards_provider_yaml = module.azure_db_logs.grafana_dashboards_provider_yaml # 대시보드 폴더 지정
  grafana_dashboard_pg_json        = module.azure_db_logs.grafana_dashboard_pg_json        # 3단계 JSON
}
