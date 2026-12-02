# Terraform이 자동으로 읽는 기존 서울 PROD 설정이다. 다른 환경에서는 -var-file로 그 환경의 값을 지정한다. 비밀번호는 별도로 전달한다.
# 현재 EC2의 사설 IP다. 예전 코드의 주소를 지정하면 Terraform이 운영 Grafana를 교체할 수 있다.
grafana_private_ip = "10.20.0.9"
# 이 도메인의 공개 DNS 영역을 조회하고 웹 배포에도 같은 도메인을 전달한다.
domain = "mission-critical.site"
# AWS에서 보는 Azure DR의 출발지 IP다. Azure NAT 주소가 바뀌면 여기서 바꿔 두 보안 규칙에 반영한다.
azure_dr_nat_public_ip = "4.230.9.84"
# 정적 웹 파일이 있는 기존 버킷이다. 새 고객은 전 세계에서 중복되지 않는 버킷 이름을 선택한다.
static_bucket_name = "petclinic-prod-static"
# 현재 CloudFront 방화벽 이름을 유지해 기존 방화벽과 지표를 계속 사용한다.
web_acl_name = "CreatedByCloudFront-39992858"
# APP의 GitHub Actions가 사용하는 기존 IAM 역할이다. 이 역할에 현재 웹 배포 대상에 대한 권한을 붙인다.
web_deploy_role_name = "web-build-image-s3-cloudfront-role"
# RDS를 삭제할 때 만들 마지막 백업의 이름이다. 같은 이름의 백업이 이미 있으면 삭제 전에 새 이름을 정한다.
final_snapshot_identifier = "petclinic-was-db-poc-final"
