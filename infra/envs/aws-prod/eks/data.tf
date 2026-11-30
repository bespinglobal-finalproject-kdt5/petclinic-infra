# 서비스 VPC와 앱 서브넷을 ID로 조회한다. cluster.tf는 이 결과로 DNS 설정과 두 가용 영역 배치를 검증한다.
data "aws_vpc" "service" {
  id = var.service_vpc_id
}

# 서비스 VPC의 키(app_1, app_2)로 조회한다. ID는 서브넷이 생성될 때 정해진다.
data "aws_subnet" "private" {
  for_each = var.app_subnet_ids_by_name
  id       = each.value
}

# 클러스터의 OIDC 발급자 인증서에서 IAM 신뢰 설정에 쓸 지문을 구한다.
data "tls_certificate" "oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}
