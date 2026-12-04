# Compose·cloud-init만 이 파일. VM 본체는 vm.tf 의 custom_data 로 붙인다.
# YAML은 observability-ec2/docker 원본을 읽는다. 모듈 안에 복사하지 않는다.

locals {
  compose_dir = "${path.module}/../../../observability-ec2/docker"

  cloudinit = templatefile("${path.module}/cloud-init.yaml", {
    admin_username = var.admin_username
    compose_b64    = base64encode(file("${local.compose_dir}/docker-compose.yml"))
    prometheus_b64 = base64encode(file("${local.compose_dir}/prometheus.yml"))
    loki_b64       = base64encode(file("${local.compose_dir}/loki-config.yaml"))
    env_b64        = base64encode("GF_SECURITY_ADMIN_PASSWORD=${var.grafana_admin_password}\n")
  })
}
