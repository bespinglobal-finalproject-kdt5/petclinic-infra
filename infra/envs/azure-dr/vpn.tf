# 파일럿 라이트의 상시 경로는 Flexible Server 구독이다. 터널 끝점을 VM에 두면 그 VM 재시작이 구독 단절로 보인다.
# 새 VPN Gateway는 VpnGw1 배포가 거절된다. Azure가 VpnGw1AZ만 받는다.
# 가용영역 SKU의 공인 IP는 1·2·3을 함께 지정해야 한다. NAT Public-IP와 다른 주소이고, NLB 보안 그룹은 계속 NAT 주소를 본다.
# AWS 1번 터널 주소와 PSK가 생기기 전에는 Local Network Gateway를 만들지 않는다. 구독 SQL은 이 파일 밖이다.

resource "azurerm_public_ip" "vpn_gateway" {
  name                = "Pet-DR-vpngw-pip"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
}

resource "azurerm_virtual_network_gateway" "aws" {
  name                = "Pet-DR-vpngw"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  type       = "Vpn"
  vpn_type   = "RouteBased"
  generation = "Generation1"
  sku        = "VpnGw1AZ"

  active_active = false
  bgp_enabled   = false

  ip_configuration {
    name                          = "default"
    public_ip_address_id          = azurerm_public_ip.vpn_gateway.id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.gateway.id
  }
}

resource "azurerm_local_network_gateway" "aws_tunnel1" {
  count = var.aws_tunnel1_address == null ? 0 : 1

  name                = "Pet-DR-lng-aws"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
  gateway_address     = var.aws_tunnel1_address
  address_space       = ["10.10.0.0/22"]
}

resource "azurerm_virtual_network_gateway_connection" "aws_tunnel1" {
  count = var.aws_tunnel1_address == null ? 0 : 1

  name                = "Pet-DR-vpn-aws"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  type                       = "IPsec"
  connection_protocol        = "IKEv2"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.aws.id
  local_network_gateway_id   = azurerm_local_network_gateway.aws_tunnel1[0].id
  shared_key                 = var.vpn_shared_key

  lifecycle {
    precondition {
      condition     = var.vpn_shared_key != null
      error_message = "AWS 1번 터널 주소를 넣을 때는 vpn_shared_key도 terraform.tfvars에 둔다."
    }
  }
}
