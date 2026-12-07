terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

locals {
  build_name      = "petclinic-prod-build"
  management_name = "petclinic-prod-management"
  grafana_name    = "petclinic-prod-grafana"
  tags            = { project = "petclinic", environment = "prod", component = "management" }
  # JSON 원문은 39KB라 EC2 user-data 16KB에 들어가지 않는다. gzip한 뒤 부팅 스크립트가 푼다.
  grafana_user_data = templatefile("${path.module}/grafana-user-data.sh.tftpl", {
    compose_yml                    = file("${path.module}/../../../../observability-ec2/docker/docker-compose.yml")
    compose_cloudwatch_yml         = file("${path.module}/docker-compose.cloudwatch.yml")
    prometheus_yml                 = file("${path.module}/../../../../observability-ec2/docker/prometheus.yml")
    loki_yaml                      = file("${path.module}/../../../../observability-ec2/docker/loki-config.yaml")
    grafana_datasources_yaml       = var.grafana_datasources_yaml
    grafana_dashboards_yaml        = file("${path.module}/grafana-dashboards.yaml")
    grafana_dashboard_overview_b64 = base64gzip(var.grafana_dashboard_overview_json)
    grafana_admin_password         = var.grafana_admin_password
  })
}
