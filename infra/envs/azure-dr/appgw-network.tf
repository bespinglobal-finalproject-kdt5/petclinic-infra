# 실제 Application Gateway가 사용 중이고 기존 state에도 있는 네트워크 자원이다.
# 선언이 빠지면 일반 apply가 삭제하려 하므로 같은 Terraform 주소로 다시 관리한다. import나 state 이동은 필요 없다.
# Application Gateway 본체는 현재 이 state의 관리 대상이 아니다. 본체를 새로 만들거나 가져오는 코드는 추가하지 않는다.

resource "azurerm_subnet" "appgw" {
  name                 = "Pet-DR-public-1"
  resource_group_name  = data.azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.services_vnet.name
  address_prefixes     = ["10.30.0.64/27"]

  # 현재 서브넷의 실제 설정을 유지한다. 이번 PR에서 아웃바운드 정책을 함께 변경하지 않는다.
  default_outbound_access_enabled = true
}

resource "azurerm_public_ip" "appgw" {
  name                = "Pet-DR-appgw-pip"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = [var.zone]
}

resource "azurerm_network_security_group" "appgw" {
  name                = "Pet-DR-appgw-nsg"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  # 기존 게이트웨이 관리 통신을 유지한다. GatewayManager 서비스 태그 범위에만 허용한다.
  security_rule {
    name                       = "allow-gateway-manager"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "65200-65535"
    source_address_prefix      = "GatewayManager"
    destination_address_prefix = "*"
  }

  # 실제 서비스 입구의 기존 HTTPS·HTTP 허용 규칙을 그대로 선언한다.
  security_rule {
    name                       = "allow-https-internet"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "allow-http-internet"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "appgw" {
  subnet_id                 = azurerm_subnet.appgw.id
  network_security_group_id = azurerm_network_security_group.appgw.id
}
