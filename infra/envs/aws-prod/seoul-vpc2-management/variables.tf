variable "availability_zone" {
  description = "Seoul availability zone for both management subnets."
  type        = string
  nullable    = false
}

variable "grafana_private_ip" {
  description = "Primary private IPv4 address for Grafana in the management subnet."
  type        = string
  default     = null
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "db_1_cidr" {
  type = string
}

variable "db_2_cidr" {
  type = string
}
