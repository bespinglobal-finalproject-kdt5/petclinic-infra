# DR 서비스 VM. Terraform은 VM과 네트워크를 관리하고, 서비스 배포는 별도로 진행한다.
# SSH는 담당자 IP에서만, 웹 요청은 실제 Application Gateway 서브넷에서만 받는다.

resource "azurerm_public_ip" "vm" {
  name                = "Pet-DR-vm-pip"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = [var.zone]
}

resource "azurerm_network_security_group" "vm" {
  name                = "Pet-DR-vm-nsg"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  security_rule {
    name                       = "ssh-from-laptop"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = "${var.my_ip}/32"
    destination_address_prefix = "*"
  }

  # 현재 Application Gateway가 VM의 80번 포트로 요청한다. 이 규칙이 없으면 apply가 기존 허용 경로를 지운다.
  security_rule {
    name                       = "allow-web-from-appgw"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = azurerm_subnet.appgw.address_prefixes[0]
    destination_address_prefix = "*"
  }

  # Azure에 등록된 단일 IP 표기를 유지한다. Grafana 조회 권한과 SSH 권한은 따로 관리한다.
  dynamic "security_rule" {
    for_each = var.vm_ssh_extra_ip == "" ? [] : [var.vm_ssh_extra_ip]
    content {
      name                       = "test-min"
      priority                   = 120
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "22"
      source_address_prefix      = security_rule.value
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_network_interface" "vm" {
  name                = "Pet-DR-vm-nic"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  ip_configuration {
    name      = "primary"
    subnet_id = azurerm_subnet.private.id
    # Application Gateway의 현재 백엔드가 이 고정 IP를 사용한다. 동적으로 바꾸면 재할당 시 연결 대상이 달라질 수 있다.
    private_ip_address_allocation = "Static"
    private_ip_address            = var.vm_private_ip
    public_ip_address_id          = azurerm_public_ip.vm.id
  }
}

resource "azurerm_network_interface_security_group_association" "vm" {
  network_interface_id      = azurerm_network_interface.vm.id
  network_security_group_id = azurerm_network_security_group.vm.id
}

resource "azurerm_linux_virtual_machine" "vm" {
  name                = "Pet-DR-vm"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  zone                = var.zone
  # 실제 운영 VM 크기를 기본값으로 사용해 일반 apply가 임의로 축소하지 않게 한다.
  size           = var.vm_size
  admin_username = var.vm_admin_username

  network_interface_ids = [
    azurerm_network_interface.vm.id,
  ]

  disable_password_authentication = true

  # 현재 VM의 관리 ID를 유지한다. 코드에서 빠지면 apply 시 제거되어 이 신원을 사용하는 Azure 접근이 끊길 수 있다.
  identity {
    type = "SystemAssigned"
  }

  admin_ssh_key {
    username   = var.vm_admin_username
    public_key = var.vm_ssh_public_key
  }

  os_disk {
    name                 = "Pet-DR-vm-os"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }
}
