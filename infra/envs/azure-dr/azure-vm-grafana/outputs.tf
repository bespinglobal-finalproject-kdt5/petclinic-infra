output "public_ip" {
  description = "SSH target. Recreated on destroy/apply."
  value       = azurerm_public_ip.this.ip_address # 노트북이 SSH할 공인 주소. apply 후에만 채워짐
}

output "private_ip" {
  description = "Azure-assigned address in Pet-DR-private-1. Not set in Terraform."
  value       = azurerm_network_interface.this.private_ip_address # Azure가 준 사설 IP. 코드에 고정값 없음
}

output "private_cidr" {
  description = "Use this /32 later as an NSG source_address_prefix."
  value       = "${azurerm_network_interface.this.private_ip_address}/32" # 나중에 다른 NSG 허용 소스로 넣을 값
}

output "ssh" {
  value = "ssh ${var.admin_username}@${azurerm_public_ip.this.ip_address}" # terraform output grafana_ssh 복붙용
}

output "url" {
  value = "http://${azurerm_public_ip.this.ip_address}:3000" # apply 후 몇 분 뒤 Compose가 뜸
}

# Plan tests cannot walk module resources. Surface the few facts they need.
output "nic_subnet_id" {
  value = one(azurerm_network_interface.this.ip_configuration).subnet_id # 이 NIC가 붙은 서브넷. 테스트용
}

output "private_ip_allocation" {
  value = one(azurerm_network_interface.this.ip_configuration).private_ip_address_allocation # Dynamic인지 확인
}

output "nsg_inbound_allows" {
  value = [
    for rule in azurerm_network_security_group.this.security_rule : [ # Inbound Allow만 골라 테스트에 넘김
      rule.protocol,                                                  # Tcp
      rule.destination_port_range,                                    # 22
      rule.source_address_prefix,                                     # my_ip/32
    ]
    if rule.direction == "Inbound" && rule.access == "Allow"
  ]
}
