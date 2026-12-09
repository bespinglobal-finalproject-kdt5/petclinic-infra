# VNet 10.30.0.0/24. ver.3 도면의 주소 공간과 맞춘다.
# GatewaySubnet 10.30.0.96/27은 예전 /25 안에도 들어가지만, 도면이 /24라 주소 공간 자체를 늘린다.
# 기존 private·db 접두어는 유지한다. GatewaySubnet에는 VPN Gateway 외 워크로드를 넣지 않는다.
#   10.30.0.0/27   private         0–31    Pet-DR-vm
#   10.30.0.32/27  db              32–63   Flexible Server
#   10.30.0.64/27  appgw           64–95   Pet-DR-public-1 (콘솔 관리, Terraform에서 생성하지 않음)
#   10.30.0.96/27  GatewaySubnet   96–127  이름은 Azure VPN Gateway가 요구하는 철자 그대로
#   10.30.0.128/25 비움            128–255 /24로 늘리며 생긴 나머지
# 노트북 입구는 VM 공인 IP. NAT 출구는 Public-IP. VPN Gateway 공인 IP는 이 NAT과 다른 주소다.

data "azurerm_resource_group" "this" {
  name = var.resource_group_name
}

resource "azurerm_virtual_network" "services_vnet" {
  name                = "Services-VNet"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  address_space       = ["10.30.0.0/24"]
}

resource "azurerm_subnet" "private" {
  name                 = "Pet-DR-private-1"
  resource_group_name  = data.azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.services_vnet.name
  address_prefixes     = ["10.30.0.0/27"]
}

resource "azurerm_subnet" "db" {
  name                 = "Pet-DR-db-1"
  resource_group_name  = data.azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.services_vnet.name
  address_prefixes     = ["10.30.0.32/27"]

  delegation {
    name = "postgresql-flexible"
    service_delegation {
      name = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/join/action",
      ]
    }
  }
}

# Azure VPN Gateway는 이 이름과 다른 서브넷에 배포되지 않는다. 워크로드를 같이 두면 게이트웨이 배포가 거절된다.
resource "azurerm_subnet" "gateway" {
  name                 = "GatewaySubnet"
  resource_group_name  = data.azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.services_vnet.name
  address_prefixes     = ["10.30.0.96/27"]
}

resource "azurerm_public_ip" "public_ip" {
  name                = "Public-IP"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = [var.zone]
}

resource "azurerm_nat_gateway" "nat_gateway" {
  name                = "NAT-Gateway"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  sku_name            = "Standard"
  zones               = [var.zone]
}

resource "azurerm_nat_gateway_public_ip_association" "nat_gateway" {
  nat_gateway_id       = azurerm_nat_gateway.nat_gateway.id
  public_ip_address_id = azurerm_public_ip.public_ip.id
}

resource "azurerm_subnet_nat_gateway_association" "private" {
  subnet_id      = azurerm_subnet.private.id
  nat_gateway_id = azurerm_nat_gateway.nat_gateway.id
}

resource "azurerm_subnet_nat_gateway_association" "db" {
  subnet_id      = azurerm_subnet.db.id
  nat_gateway_id = azurerm_nat_gateway.nat_gateway.id
}
