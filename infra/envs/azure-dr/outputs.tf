# Azure에서 인터넷으로 송신할 때 사용하는 NAT 공인 IP.
output "public_ip" {
  value = azurerm_public_ip.public_ip.ip_address
}

# AWS Customer Gateway에 적는 주소. NAT Public-IP와 다르다.
output "vpn_gateway_public_ip" {
  value = azurerm_public_ip.vpn_gateway.ip_address
}

output "postgres_fqdn" {
  value = azurerm_postgresql_flexible_server.flexible_server.fqdn
}

output "vm_public_ip" {
  value = azurerm_public_ip.vm.ip_address
}

output "vm_ssh" {
  value = "ssh ${var.vm_admin_username}@${azurerm_public_ip.vm.ip_address}"
}

output "grafana_public_ip" {
  value = module.grafana_vm.public_ip
}

output "grafana_private_ip" {
  value = module.grafana_vm.private_ip
}

output "grafana_private_cidr" {
  description = "Allocated Grafana NIC /32. Pass into a later NSG allow rule."
  value       = module.grafana_vm.private_cidr
}

output "grafana_ssh" {
  value = module.grafana_vm.ssh
}

output "grafana_url" {
  value = module.grafana_vm.url
}

output "pg_log_analytics_customer_id" {
  description = "Grafana Log Analytics DS 에 넣는 작업 영역 GUID"
  value       = module.azure_db_logs.log_analytics_customer_id
}
