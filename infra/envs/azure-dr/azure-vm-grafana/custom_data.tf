# Compose·cloud-init만 이 파일. VM 본체는 vm.tf 의 custom_data 로 붙인다.
# YAML은 observability-ec2/docker 원본을 읽는다. 모듈 안에 복사하지 않는다.

locals {
  compose_dir = "${path.module}/../../../observability-ec2/docker"

  log_overview = templatefile("${path.module}/log-overview.json.tftpl", {
    workspace_resource_id = var.log_analytics_workspace_id
    appgw_resource_id     = var.appgw_resource_id
    vpn_resource_id       = var.vpn_resource_id
  })

  cloudinit = templatefile("${path.module}/cloud-init.yaml", {
    admin_username          = var.admin_username
    compose_b64             = base64encode(file("${local.compose_dir}/docker-compose.yml"))
    compose_azure_b64       = base64encode(file("${path.module}/docker-compose.azure.yml")) # Azure DS 마운트 덮어쓰기
    prometheus_b64          = base64encode(file("${local.compose_dir}/prometheus.yml"))
    loki_b64                = base64encode(file("${local.compose_dir}/loki-config.yaml"))
    datasources_b64         = base64encode(var.grafana_datasources_yaml) # auzre-db-logs 가 구운 YAML
    dashboards_provider_b64 = base64encode(var.grafana_dashboards_provider_yaml)
    dashboard_pg_b64        = base64encode(var.grafana_dashboard_pg_json)
    log_overview_b64        = base64encode(local.log_overview)
    env_b64                 = base64encode("GF_SECURITY_ADMIN_PASSWORD=${var.grafana_admin_password}\n")
  })
}
