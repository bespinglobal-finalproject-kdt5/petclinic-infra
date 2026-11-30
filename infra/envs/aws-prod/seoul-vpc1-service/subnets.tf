# 두 가용 영역에 앱·퍼블릭·DB 서브넷을 각각 하나씩 만든다. az_index는 루트에서 전달한 AZ 순서이고 tier는 이름표와 라우팅 테이블에 사용하는 서브넷 용도다.
locals {
  service_subnets = {
    app_1    = { cidr = "10.10.0.0/24", az_index = 0, tier = "app", component = "app" }
    app_2    = { cidr = "10.10.1.0/24", az_index = 1, tier = "app", component = "app" }
    public_1 = { cidr = "10.10.2.0/27", az_index = 0, tier = "public", component = "network" }
    public_2 = { cidr = "10.10.2.32/27", az_index = 1, tier = "public", component = "network" }
    db_1     = { cidr = "10.10.2.64/27", az_index = 0, tier = "db", component = "database" }
    db_2     = { cidr = "10.10.2.96/27", az_index = 1, tier = "db", component = "database" }
  }
}

# 위 표의 각 항목을 실제 서브넷으로 만든다. 퍼블릭 서브넷도 인스턴스에 공인 IP를 자동 배정하지 않는다.
resource "aws_subnet" "service" {
  for_each                = local.service_subnets
  vpc_id                  = aws_vpc.service.id
  cidr_block              = each.value.cidr
  availability_zone       = var.availability_zones[each.value.az_index]
  map_public_ip_on_launch = false
  tags = merge(local.tags, {
    component = each.value.component
    Name      = "${local.name_prefix}-${each.value.tier}-subnet-${local.az_labels[each.value.az_index]}"
  })
}

# 서브넷의 통신 경로는 main.tf의 역할별 라우팅 테이블이 결정한다. 두 AZ에서 같은 역할의 서브넷은 같은 테이블을 사용한다.
resource "aws_route_table_association" "service" {
  for_each       = local.service_subnets
  subnet_id      = aws_subnet.service[each.key].id
  route_table_id = local.route_table_ids_by_tier[each.value.tier]
}

# EKS는 앱 서브넷 이름으로 조회하고, RDS와 NLB는 각각 두 AZ의 서브넷 ID 목록을 받는다.
locals {
  app_subnet_ids_by_name = {
    app_1 = aws_subnet.service["app_1"].id
    app_2 = aws_subnet.service["app_2"].id
  }
  db_subnet_ids     = [aws_subnet.service["db_1"].id, aws_subnet.service["db_2"].id]
  public_subnet_ids = [aws_subnet.service["public_1"].id, aws_subnet.service["public_2"].id]
}
