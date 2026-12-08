# 서울로 나가는 허용과 거부를 Pet-DR-db-1에 묶으려고 NSG를 추가한다.
resource "azurerm_network_security_group" "db" {
  name                = "Pet-DR-db-nsg"
  resource_group_name = data.azurerm_resource_group.this.name
  location            = data.azurerm_resource_group.this.location
}

# writer가 두 가용 영역을 오가므로 5432 목적지를 DB 서브넷 두 개로 적는다.
locals {
  rds_db_subnets = {
    az_a = { cidr = "10.10.2.64/27", priority = 100 }
    az_c = { cidr = "10.10.2.96/27", priority = 110 }
  }
}

# 구독 패킷만 서울 RDS 5432로 나가게 허용한다.
resource "azurerm_network_security_rule" "db_to_rds_5432" {
  for_each = local.rds_db_subnets

  name                        = "pg-to-rds-${each.key}"
  resource_group_name         = data.azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.db.name
  priority                    = each.value.priority
  direction                   = "Outbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "5432"
  source_address_prefix       = "10.30.0.32/27"
  destination_address_prefix  = each.value.cidr
}

# 5432 외의 서울 VPC 접근을 막는다.
resource "azurerm_network_security_rule" "deny_other_to_seoul" {
  name                        = "deny-other-to-seoul-vpc"
  resource_group_name         = data.azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.db.name
  priority                    = 200
  direction                   = "Outbound"
  access                      = "Deny"
  protocol                    = "*"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = "10.30.0.32/27"
  destination_address_prefix  = "10.10.0.0/22"
}

# 서울에서 Flexible Server로 들어오는 연결을 막는다. 구독은 반대 방향이다.
resource "azurerm_network_security_rule" "deny_seoul_inbound" {
  name                        = "deny-seoul-vpc-inbound"
  resource_group_name         = data.azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.db.name
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Deny"
  protocol                    = "*"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = "10.10.0.0/22"
  destination_address_prefix  = "10.30.0.32/27"
}

# 이 NSG를 Flexible Server 서브넷에 붙인다.
resource "azurerm_subnet_network_security_group_association" "db" {
  subnet_id                 = azurerm_subnet.db.id
  network_security_group_id = azurerm_network_security_group.db.id
}
