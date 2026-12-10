variable "azure_subscription_id" {
  type        = string
  description = "az account show --query id -o tsv 로 확인한 구독. tfvars 에만 둔다."
}

variable "log_application_gateway_name" {
  type        = string
  default     = "Pet-DR-appgw"
  nullable    = true
  description = "접속 로그를 수집할 콘솔 관리 Application Gateway 이름. 새 환경에서 아직 만들지 않았다면 null로 둔다. 본체를 Terraform으로 만들거나 import하지 않는다."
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
