# Azure VPN Gateway 공인 IP가 나온 뒤에만 만든다. 구독 host와 NLB는 이 파일에서 바꾸지 않는다.
# 정적 라우트 10.30.0.0/24는 VPN Connection에 붙인다. DB 라우트 테이블로 넣는 줄은 3번이다.
# 터널은 AWS가 2개 만든다. Azure Connection은 1번 터널만 본다. 2번은 1번이 UP인 뒤의 다음 연결이다.
# Customer Gateway ASN 65000은 BGP를 돌리려고 적은 값이 아니다. AWS가 정적 연결에도 ASN을 요구한다.

resource "aws_vpn_gateway" "azure_dr" {
  count = var.azure_vpn_gateway_public_ip == null ? 0 : 1

  vpc_id          = aws_vpc.service.id
  amazon_side_asn = 64512

  tags = {
    Name = "petclinic-azure-dr-vgw"
  }
}

resource "aws_customer_gateway" "azure_dr" {
  count = var.azure_vpn_gateway_public_ip == null ? 0 : 1

  bgp_asn    = 65000
  ip_address = var.azure_vpn_gateway_public_ip
  type       = "ipsec.1"

  tags = {
    Name = "petclinic-azure-dr-cgw"
  }
}

resource "aws_vpn_connection" "azure_dr" {
  count = var.azure_vpn_gateway_public_ip == null ? 0 : 1

  vpn_gateway_id      = aws_vpn_gateway.azure_dr[0].id
  customer_gateway_id = aws_customer_gateway.azure_dr[0].id
  type                = "ipsec.1"
  static_routes_only  = true

  tunnel1_ike_versions   = ["ikev2"]
  tunnel2_ike_versions   = ["ikev2"]
  tunnel1_startup_action = "add"
  tunnel2_startup_action = "add"

  tags = {
    Name = "petclinic-azure-dr-vpn"
  }
}

resource "aws_vpn_connection_route" "azure_dr" {
  count = var.azure_vpn_gateway_public_ip == null ? 0 : 1

  destination_cidr_block = "10.30.0.0/24"
  vpn_connection_id      = aws_vpn_connection.azure_dr[0].id
}

# DB 서브넷에서 Azure VNet으로 답하게 VGW 경로를 추가한다. 0.0.0.0/0는 넣지 않는다.
resource "aws_route" "db_to_azure" {
  count = var.azure_vpn_gateway_public_ip == null ? 0 : 1

  route_table_id         = aws_route_table.service_private.id
  destination_cidr_block = "10.30.0.0/24"
  gateway_id             = aws_vpn_gateway.azure_dr[0].id
}
