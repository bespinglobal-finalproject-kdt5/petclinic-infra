module "server" {
  source               = "./server"
  ubuntu_ami_id        = data.aws_ami.ubuntu.id
  vpc_id               = aws_vpc.management.id
  build_subnet_id      = aws_route_table_association.management_public.subnet_id
  management_subnet_id = aws_route_table_association.management.subnet_id
  # 사이트에서 정한 주소가 실제 EC2까지 전달되어야 기존 Grafana IP로 계속 접속할 수 있다.
  grafana_private_ip              = var.grafana_private_ip
  grafana_admin_password          = var.grafana_admin_password
  grafana_datasources_yaml        = var.grafana_datasources_yaml
  grafana_dashboard_overview_json = var.grafana_dashboard_overview_json
}
