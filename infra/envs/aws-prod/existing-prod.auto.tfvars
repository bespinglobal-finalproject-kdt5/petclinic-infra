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

# 팀이 이미 승인하고 앱을 초대한 운영 채널이다.
alarm_slack_channel = { workspace_id = "T8RKS1QE9", channel_id = "C8R0338V7" }

# 운영 리스너에서 가중치 100인 대상이다. 배포 색상 전환 시 감시 대상도 갱신한다.
alarm_active_target_tag = "petclinic/petclinic-internal:petclinic-petclinic-internal:HTTPRoute-petclinic-was-blue:http"

# 화면은 S3만 정상이어도 열린다. DB 조회가 성공해야 정상 문구를 주는 WAS 경로도 따로 검사한다.
# API 경로는 준비해 두되 api_external_check_ready 기본 false에서는 웹 검사만 생성한다.
external_checks = {
  web = { path = "/petclinic/", marker = "SpringPetclinicAngular" }
  api = { path = "/petclinic/api/health/database", marker = "PETCLINIC_DB_OK" }
}

# 활성 WAS HPA의 최소 2개와 맞춘다.
alarm_min_healthy_targets = 2
