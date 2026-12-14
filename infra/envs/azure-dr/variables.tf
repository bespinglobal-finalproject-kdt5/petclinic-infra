variable "azure_subscription_id" {
  type        = string
  description = "az account show --query id -o tsv 로 확인한 구독. tfvars 에만 둔다."
}

# 포털에 이미 있는 리소스 그룹. Terraform 이 이 그룹을 새로 만들지 않는다.
variable "resource_group_name" {
  type    = string
  default = "FINAL"
}

variable "zone" {
  type    = string
  default = "1"
}

# 노트북 공인 IP. /32 는 NSG 가 붙인다. checkip.amazonaws.com 결과만 넣는다.
variable "my_ip" {
  type = string
}

variable "vm_ssh_extra_ip" {
  type        = string
  nullable    = false
  description = "서비스 VM의 test-min 규칙으로 SSH를 허용할 추가 IPv4 주소 한 개. 해제하려면 빈 문자열을 명시한다."

  validation {
    condition = var.vm_ssh_extra_ip == "" || (
      can(cidrnetmask("${var.vm_ssh_extra_ip}/32")) && var.vm_ssh_extra_ip != var.my_ip
    )
    error_message = "my_ip와 다른 IPv4 주소 한 개를 CIDR 없이 입력하거나 빈 문자열로 해제하세요."
  }
}

variable "vm_admin_username" {
  type    = string
  default = "azureuser"
}

variable "vm_size" {
  type        = string
  description = "DR 서비스 VM 크기. 기본값은 현재 Azure 운영 크기이며 다른 환경에서는 tfvars로 지정한다."
  default     = "Standard_D4s_v5"
}

variable "vm_private_ip" {
  type        = string
  description = "DR 서비스 VM의 고정 사설 IP. 현재 Application Gateway의 백엔드 주소와 같아야 한다."
  default     = "10.30.0.4"
}

# ssh-ed25519 또는 ssh-rsa 2048 이상 공개키 한 줄. tfvars 에만 둔다.
variable "vm_ssh_public_key" {
  type = string
}

variable "db_administrator_login" {
  type    = string
  default = "petclinic"
}

# 숫지만이면 Azure 가 거절할 수 있다. tfvars 에만 둔다.
variable "db_administrator_password" {
  type      = string
  sensitive = true
}

# AWS Site-to-Site VPN 1번 터널의 바깥 공인 IP. 게이트웨이만 만드는 적용에서는 비운다.
# 구독 host로 쓰지 않는다. 구독 host는 RDS writer 사설 IP다.
variable "aws_tunnel1_address" {
  type    = string
  default = null
}

# AWS가 발급한 1번 터널 PSK. terraform.tfvars에만 둔다.
variable "vpn_shared_key" {
  type      = string
  sensitive = true
  default   = null
}

variable "log_application_gateway_name" {
  type        = string
  default     = "Pet-DR-appgw"
  description = "접속 로그를 보낼 기존 Application Gateway의 이름. 본체를 아직 만들지 않았다면 null로 둔다."
}

variable "grafana_public_until" {
  type        = string
  default     = null
  description = "Grafana TCP 3000 임시 공개 종료 시각(RFC 3339). null이면 기존 IP만 허용한다. 종료 후 새 plan과 apply가 필요하다."

  validation {
    condition     = var.grafana_public_until == null || can(timecmp(var.grafana_public_until, var.grafana_public_until))
    error_message = "공개 종료 시각은 시간대가 포함된 RFC 3339 형식 또는 null이어야 합니다."
  }
}

variable "grafana_viewer_ip" {
  type        = string
  nullable    = false
  description = "Grafana 웹 화면만 허용할 추가 IPv4 주소. 추가 접속을 해제하려면 빈 문자열을 명시한다."

  validation {
    condition = var.grafana_viewer_ip == "" || (
      can(cidrnetmask("${var.grafana_viewer_ip}/32")) && var.grafana_viewer_ip != var.my_ip
    )
    error_message = "my_ip와 다른 IPv4 주소 한 개를 CIDR 없이 입력하거나 빈 문자열로 해제하세요."
  }
}
