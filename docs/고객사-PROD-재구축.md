# 기존 PROD에 배포 출력을 추가하는 순서

이 변경은 서울 PROD의 기존 workload state에 적용한다. 버킷·key, Grafana EC2, Azure DR의 PostgreSQL 보안 그룹 규칙 두 개는 기존 Terraform 주소를 유지한다. 별도 import나 state 이동 절차는 없다.

## 무엇이 바뀌는가

| 항목 | 기존 동작 | 변경 후 |
|---|---|---|
| Grafana | 사설 IP를 지정하고 최초 부팅 스크립트 변경 시 EC2를 교체한다. 루트 볼륨은 종료 시 삭제된다. | 운영 설정에서 현재 주소 `10.20.0.9`를 지정하고 실제 사설 IP를 output으로 확인한다. 이미 실행한 user data를 다시 적용하지 않는다. 이후 운영 서버의 소프트웨어 변경은 별도 배포로 처리한다. |
| 빌드 호스트 → RDS | 보안 그룹에 이전 빌드 호스트 IP가 고정돼 있다. | 빌드 EC2에서 얻은 /32를 보안 그룹과 DB 쪽 반환 경로에 쓴다. 빌드 서브넷에는 두 DB 서브넷으로 향하는 피어링 경로를 추가한다. |
| 고객·사이트별 값 | 도메인·정적 버킷·WAF 이름·Azure NAT IP·최종 스냅샷 이름이 각 모듈에 흩어져 있다. | 현재 PROD의 비밀이 아닌 값은 `existing-prod.auto.tfvars`에 모으고 모듈은 변수를 참조한다. 기존 운영 배포 명령과 Secret tfvars를 계속 사용할 수 있다. |
| KUBER·APP 배포 대상 | 클러스터 산출값과 정적 웹 배포 대상을 다른 저장소에서 따로 맞춰야 한다. | `kubernetes_deploy`는 새 구성을 렌더링할 값, `web_deploy`는 APP이 사용할 버킷·배포 ID를 제공한다. 같은 웹 설정을 SSM에 게시한다. |

```hcl
# 변경 전. 빌드 호스트를 다시 만들면 이 주소가 달라질 수 있다.
cidr_ipv4 = "10.20.0.58/32"

# 변경 후. root가 EC2에서 얻은 실제 IP로 /32를 만들어 전달한다.
cidr_ipv4 = var.build_host_cidr
```

## 반영 순서

1. 계정과 backend를 먼저 대조한다. 현재 PROD의 계정은 `723926525504`이고 workload key는 `petclinic/aws-prod/terraform.tfstate`다. 운영 입력에는 기존 AZ 순서·관리자·트래픽 플래그를 유지한다.
2. bootstrap의 `web_deploy_role_arn`에 APP의 실제 역할 ARN을 넣고 bootstrap plan을 검토한다. PR Plan 역할이 해당 인라인 정책과 비밀이 없는 SSM 파라미터를 읽게 된다.
3. workload plan을 확인한다. 이 변경을 준비할 때 실제 PROD에서 SSM과 APP 인라인 정책 생성 2건, 빌드·DB 라우팅 테이블 수정 2건이 나왔다. Grafana와 두 DR 보안 그룹 규칙은 같은 주소에서 모두 `no-op`이었다. 삭제·교체·주소 이동은 0건이었다. 이후 다른 PR이 병합되면 최신 main을 기준으로 다시 확인한다.
4. 승인된 운영 배포로 두 출력을 게시한 뒤 KUBER·APP 전환을 진행한다. 로컬에서는 `terraform output -json kubernetes_deploy`로 확인하고 APP은 OIDC 역할로 `/petclinic/prod/web-deploy`를 읽는다.

이 PR의 검증 범위는 기존 PROD의 인프라 변경 계획이다. 빈 계정 설치, 운영 전체 해체, 백업에서의 실제 데이터 복원은 별도 리허설 대상이다.
