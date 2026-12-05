# Terraform이 자동으로 읽는 기존 서울 PROD 설정이다. 다른 환경에서는 -var-file로 그 환경의 값을 지정한다. 비밀번호는 별도로 전달한다.
# 현재 EC2의 사설 IP다. 예전 코드의 주소를 지정하면 Terraform이 운영 Grafana를 교체할 수 있다.
grafana_private_ip = "10.20.0.9"
# CloudFront와 인증서 검증에 사용할 공개 DNS 영역의 이름이다.
domain = "mission-critical.site"
# AWS에서 보는 Azure DR의 출발지 IP다. Azure NAT 주소가 바뀌면 여기서 바꿔 두 보안 규칙에 반영한다.
azure_dr_nat_public_ip = "4.230.9.84"
# 정적 웹 파일이 있는 기존 버킷이다. 새 고객은 전 세계에서 중복되지 않는 버킷 이름을 선택한다.
static_bucket_name = "petclinic-prod-static"
# 현재 CloudFront 방화벽 이름을 유지해 기존 방화벽과 지표를 계속 사용한다.
web_acl_name = "CreatedByCloudFront-39992858"
# RDS를 삭제할 때 만들 마지막 백업의 이름이다. 같은 이름의 백업이 이미 있으면 삭제 전에 새 이름을 정한다.
final_snapshot_identifier = "petclinic-was-db-poc-final"

# backend.tf와 공용 tfvars의 실제 저장 경로에 맞춘다. 다른 환경에서는 그 환경의 파일 ARN으로 바꾼다.
# 버킷 전체가 아닌 두 파일만 지정해 불필요한 읽기 로그와 비용을 줄인다.
terraform_audit_object_arns = [
  "arn:aws:s3:::petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate",
  "arn:aws:s3:::petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json",
]
