variable "resource_group_name" {
  type = string # 이미 있는 Pet-DR RG 이름. 모듈이 RG를 만들지 않음
}

variable "location" {
  type = string # RG 지역. 보통 Korea Central
}

variable "zone" {
  type = string # 가용영역 번호. VM·공인 IP가 같이 씀
}

variable "subnet_id" {
  type        = string # Pet-DR-private-1 의 Azure ID
  description = "Pet-DR-private-1. Private IP is assigned by Azure at create."
}

variable "my_ip" {
  type        = string # 노트북 공인 IPv4. /32는 NSG에서 붙임
  description = "Laptop public IPv4. NSG appends /32."
}

variable "admin_username" {
  type = string # SSH 계정. 루트 azure-dr의 vm_admin_username
}

variable "ssh_public_key" {
  type = string # ssh-rsa/ed25519 공개키 한 줄. DR-DB-key 짝
}

variable "grafana_admin_password" {
  type        = string
  sensitive   = true
  default     = "petclinic" # 연습용. 상위 모듈에서 덮어쓸 수 있음. state·custom_data에 들어감
  description = "Grafana admin 비밀번호. Compose .env 로 전달."
}

variable "resource_group_id" { # RG Azure ID. 이름과 다름
  type        = string
  description = "Monitoring Reader 를 Grafana MSI 에 붙일 RG 범위."
}

variable "log_analytics_workspace_id" { # LAW 리소스 ID. GUID 아님
  type        = string
  description = "Log Analytics Reader 범위. auzre-db-logs 출력."
}

variable "grafana_datasources_yaml" { # auzre-db-logs 가 apply GUID 로 구운 파일
  type        = string
  description = "Grafana provisioning datasources YAML."
}

variable "grafana_dashboards_provider_yaml" {
  type        = string
  description = "Grafana dashboard provider YAML. options.path 는 Compose 마운트와 같아야 한다."
}

variable "grafana_dashboard_pg_json" {
  type        = string
  description = "Azure DR PostgreSQL 대시보드 JSON. custom_data 에 들어가 VM 이 교체될 수 있다."
}

variable "public_web_access" {
  type        = bool
  default     = false
  nullable    = false
  description = "별도 규칙으로 Grafana TCP 3000만 모든 IPv4 주소에 임시 허용한다."
}

variable "viewer_ip" {
  type        = string
  description = "Grafana 웹 전용 추가 IPv4 주소. 빈 문자열이면 추가 IP 규칙을 생략한다."
}

variable "appgw_resource_id" {
  type        = string
  description = "접속 로그를 조회할 Application Gateway ID. 본체가 없을 때는 빈 문자열."
}

variable "vpn_resource_id" {
  type        = string
  description = "터널 및 협상 이벤트를 조회할 VPN Gateway ID."
}
