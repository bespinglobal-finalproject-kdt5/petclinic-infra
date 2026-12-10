terraform {
  required_version = "= 1.12.2"
  required_providers { grafana = { source = "grafana/grafana", version = "= 3.25.9" } }
  backend "s3" {
    key          = "petclinic/grafana-alerts/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
# 승인된 사설 경로에서 GRAFANA_URL과 GRAFANA_AUTH를 환경 변수로 전달한다.
provider "grafana" {}
variable "namespace" { default = "petclinic" }
variable "active_deployment" { type = string }
variable "active_hpa" { type = string }
variable "prometheus_uid" { type = string }
variable "eks_node_job" { type = string }
variable "slack_webhook" {
  type      = string
  sensitive = true
}
# 지표가 아직 없는 규칙까지 켜면 실제 장애 대신 NoData 알림만 반복된다.
# Explore에서 쿼리와 대상을 확인한 이름만 명시적으로 선택한다.
variable "enabled_rule_names" {
  type    = set(string)
  default = []
  validation {
    condition = alltrue([for name in var.enabled_rule_names : contains([
      "was-ready", "was-restarts", "was-pool", "hpa-max", "node-cpu", "node-memory",
      "grafana-disk-warning", "grafana-disk-critical"
    ], name)])
    error_message = "정의된 8개 경보 이름 중 수집을 확인한 항목만 지정하세요."
  }
}
resource "grafana_folder" "alerts" { title = "PetClinic 운영 경보" }
resource "grafana_contact_point" "slack" {
  name = "petclinic-operations-slack"
  slack {
    url                     = var.slack_webhook
    disable_resolve_message = false
  }
}
locals {
  rules = {
    was-ready             = { title = "활성 WAS 가용 수 부족", expr = "max(kube_deployment_spec_replicas{namespace=\"${var.namespace}\",deployment=\"${var.active_deployment}\"} - kube_deployment_status_replicas_available{namespace=\"${var.namespace}\",deployment=\"${var.active_deployment}\"})", op = "gt", threshold = 0, hold = "2m" }
    was-restarts          = { title = "활성 WAS 반복 재시작", expr = "sum(increase(kube_pod_container_status_restarts_total{namespace=\"${var.namespace}\",pod=~\"${var.active_deployment}-.+\"}[5m]))", op = "gt", threshold = 1, hold = "0s" }
    was-pool              = { title = "WAS DB 연결 풀 사용률 증가", expr = "100 * max by (pod,pool) (hikaricp_connections_active{app=\"${var.active_deployment}\",pod=~\"${var.active_deployment}-.+\"}) / max by (pod,pool) (hikaricp_connections_max{app=\"${var.active_deployment}\",pod=~\"${var.active_deployment}-.+\"})", op = "gt", threshold = 85, hold = "3m" }
    hpa-max               = { title = "WAS 자동 확장 한도 도달", expr = "max(kube_horizontalpodautoscaler_status_current_replicas{namespace=\"${var.namespace}\",horizontalpodautoscaler=\"${var.active_hpa}\"}) / max(kube_horizontalpodautoscaler_spec_max_replicas{namespace=\"${var.namespace}\",horizontalpodautoscaler=\"${var.active_hpa}\"})", op = "gt", threshold = 0.9999, hold = "10m" }
    node-cpu              = { title = "EKS 노드 CPU 사용률 증가", expr = "100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{job=\"${var.eks_node_job}\",mode=\"idle\"}[5m])))", op = "gt", threshold = 80, hold = "5m" }
    node-memory           = { title = "EKS 노드 메모리 사용률 증가", expr = "100 * (1 - node_memory_MemAvailable_bytes{job=\"${var.eks_node_job}\"} / node_memory_MemTotal_bytes{job=\"${var.eks_node_job}\"})", op = "gt", threshold = 80, hold = "5m" }
    grafana-disk-warning  = { title = "Grafana 루트 디스크 80% 초과", expr = "100 * (1 - node_filesystem_avail_bytes{job=\"petclinic-grafana-host\",mountpoint=\"/\"} / node_filesystem_size_bytes{job=\"petclinic-grafana-host\",mountpoint=\"/\"})", op = "gt", threshold = 80, hold = "2m" }
    grafana-disk-critical = { title = "Grafana 루트 디스크 90% 초과", expr = "100 * (1 - node_filesystem_avail_bytes{job=\"petclinic-grafana-host\",mountpoint=\"/\"} / node_filesystem_size_bytes{job=\"petclinic-grafana-host\",mountpoint=\"/\"})", op = "gt", threshold = 90, hold = "2m" }
  }
}
# 별도 폴더에서 이 규칙들의 수신처만 지정한다. 기존 전역 알림 정책을 덮어쓰지 않는다.
resource "grafana_rule_group" "service" {
  count            = length(var.enabled_rule_names) == 0 ? 0 : 1
  name             = "PetClinic 지표"
  folder_uid       = grafana_folder.alerts.uid
  interval_seconds = 60
  dynamic "rule" {
    for_each = { for name, rule in local.rules : name => rule if contains(var.enabled_rule_names, name) }
    content {
      name           = rule.value.title
      condition      = "B"
      for            = rule.value.hold
      no_data_state  = "NoData"
      exec_err_state = "Error"
      annotations    = { summary = rule.value.title }
      labels         = { service = "petclinic", signal = rule.key }
      notification_settings { contact_point = grafana_contact_point.slack.name }
      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_uid
        relative_time_range {
          from = 600
          to   = 0
        }
        model = jsonencode({ refId = "A", expr = rule.value.expr, instant = true, range = false, datasource = { type = "prometheus", uid = var.prometheus_uid } })
      }
      data {
        ref_id         = "B"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 0
          to   = 0
        }
        model = jsonencode({
          refId      = "B", type = "threshold", expression = "A", datasource = { type = "__expr__", uid = "__expr__" },
          conditions = [{ type = "query", evaluator = { type = rule.value.op, params = [rule.value.threshold] }, operator = { type = "and" }, query = { params = ["B"] }, reducer = { type = "last", params = [] } }]
        })
      }
    }
  }
}
