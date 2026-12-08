variable "azure_subscription_id" {
  type        = string
  description = "FINAL이 있는 구독 ID. terraform.tfvars에만 둔다."
}

variable "resource_group_name" {
  type    = string
  default = "FINAL"
}

# state 컨테이너에 Contributor를 받은 것과 같은 Entra 보안 그룹의 개체 ID.
variable "team_group_object_id" {
  type        = string
  description = "입력 Blob을 읽기만 할 팀 보안 그룹의 개체 ID."
  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.team_group_object_id))
    error_message = "Entra 보안 그룹의 개체 ID(GUID)를 넣는다."
  }
}
