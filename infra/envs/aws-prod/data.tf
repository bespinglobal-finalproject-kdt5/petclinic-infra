data "aws_route53_zone" "public" {
  # 이미 도메인에 연결된 공개 DNS 영역을 이름으로 찾는다. imports.tf가 이 ID를 사용해 기존 영역을 Terraform 관리에 넣는다.
  name         = var.domain
  private_zone = false
}
