# Pet-DR-db-1에서 서울 10.10.0.0/22만 VPN Gateway로 보내려고 라우트 테이블을 추가한다.
resource "azurerm_route_table" "db" {
  name                = "Pet-DR-db-rt"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location

  bgp_route_propagation_enabled = false

  route {
    name           = "to-seoul-services"
    address_prefix = "10.10.0.0/22"
    next_hop_type  = "VirtualNetworkGateway"
  }
}

# 이 경로를 Flexible Server 서브넷에만 연결한다. Pet-DR-vm 서브넷은 구독 출발지가 아니다.
resource "azurerm_subnet_route_table_association" "db" {
  subnet_id      = azurerm_subnet.db.id
  route_table_id = azurerm_route_table.db.id
}
