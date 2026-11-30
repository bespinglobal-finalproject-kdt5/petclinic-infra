# 클러스터와 워커 노드에는 이름을 제외한 서브넷 ID만 전달한다.
locals {
  app_subnet_ids = values(var.app_subnet_ids_by_name)
}
