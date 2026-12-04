module "grafana_vm" {
  source              = "./azure-vm-grafana"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  zone                = var.zone
  subnet_id           = azurerm_subnet.private.id
  my_ip               = var.my_ip
  admin_username      = var.vm_admin_username
  ssh_public_key      = var.vm_ssh_public_key
}
