variable "resource_group_name" {
  type        = string
  description = "로그 수집 자원을 둘 기존 DR 리소스 그룹."
}

variable "location" {
  type        = string
  description = "기존 Log Analytics와 서비스 VM이 있는 리전."
}

variable "log_analytics_workspace_id" {
  type        = string
  description = "DB 로그도 저장하는 기존 Log Analytics의 리소스 ID. 새 저장소는 만들지 않는다."
}

variable "service_vm_id" {
  type        = string
  description = "WEB·WAS를 실행하는 서비스 VM의 ID. Grafana VM이 아니다. 시스템 할당 관리 ID가 필요하다."
}

variable "vpn_gateway_id" {
  type        = string
  description = "AWS와 연결하는 기존 VPN Gateway의 ID."
}

variable "application_gateway_enabled" {
  type        = bool
  description = "콘솔에서 만든 Application Gateway가 있을 때만 접속 로그를 설정한다."
}

variable "application_gateway_id" {
  type        = string
  nullable    = true
  description = "조회한 기존 Application Gateway ID. 게이트웨이가 없는 환경에서는 null."
}
