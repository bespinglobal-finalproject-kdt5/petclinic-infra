variable "availability_zone" {
  description = "Seoul availability zone for both management subnets."
  type        = string
  nullable    = false
}

variable "grafana_admin_password" {
  type      = string
  sensitive = true
}

variable "db_subnet_cidrs" { type = list(string) }
