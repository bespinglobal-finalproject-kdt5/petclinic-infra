# 기존 PROD에 배포 출력을 추가하는 순서

이 변경은 서울 PROD의 기존 workload state에 적용한다. 버킷·key, Grafana EC2, Azure DR의 PostgreSQL 보안 그룹 규칙 두 개는 기존 Terraform 주소를 유지한다. 별도 import나 state 이동 절차는 없다.

## 기존 코드와 비교하면 재구축 때 무엇이 달라지나

기존 `main`에서는 빌드 서버를 다시 만들 때 AWS가 새 IP를 줄 수 있는데도 DB 접속 규칙은 예전 IP를 기억했다. #85에서는 AWS가 정한 값은 만든 자원에서 읽고, 고객이 정하는 값은 운영 설정 파일에서 읽는다. 서버를 새로 만드는 일과 그 서버에 데이터를 복구하는 일은 각각 확인해야 한다.

### 1. 삭제할 때

| 대상 | 기존 main | #85에서 달라지는 점 |
|---|---|---|
| RDS 마지막 백업 | DB를 삭제할 때마다 같은 백업 이름을 요청했다. 지난번 백업이 남아 있으면 같은 이름을 다시 쓸 수 없다. | 삭제 전에 `final_snapshot_identifier`로 아직 쓰지 않은 이름을 지정해 운영 DB 설정에 먼저 반영할 수 있다. 이름의 중복 여부는 운영자가 확인한다. 기존의 RDS 삭제 보호도 계속 적용된다. |
| Grafana | 설치 스크립트를 조금만 고쳐도 일반 apply에서 서버 교체가 계획될 수 있었다. 서버가 종료되면 루트 디스크도 삭제된다. | 스크립트 수정만으로 기존 서버를 교체하지 않는다. EC2 자체를 의도적으로 삭제하면 여전히 루트 디스크가 삭제된다. 디스크에만 있던 대시보드나 데이터가 필요하면 별도 백업이 필요하다. |
| 운영 PR 검사 | 변경 계획에 삭제가 들어 있어도 요약에 표시하고 넘어갔다. | 삭제·교체가 포함되면 AWS 운영 PR 검사를 실패시킨다. 이 검사는 GitHub에서 실행하는 일반 plan에만 적용된다. |

**현재 구성으로는 운영 전체를 한 번에 destroy할 수 없다.** 기존 코드와 #85 모두 도메인의 Route 53 영역, 인증서 두 개, 인증서 검증용 DNS 레코드에 `prevent_destroy`가 있어 Terraform이 전체 삭제 계획을 거부한다. 별도로 RDS는 AWS의 삭제 보호가 켜져 있고, 일부 로그 버킷은 객체가 남아 있으면 삭제할 수 없다. [DNS 보호](../infra/envs/aws-prod/cloudfront/dns.tf) · [인증서 보호](../infra/envs/aws-prod/cloudfront/acm.tf) · [RDS 삭제·백업 설정](../infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf) · [감사 버킷 설정](../infra/envs/aws-prod/S3/audit.tf)

### 2. 자원을 다시 만들 때

| 대상 | 기존 main으로 다시 apply하면 | #85로 다시 apply하면 |
|---|---|---|
| 빌드 서버 → DB | 새 서버가 예를 들어 `10.20.0.61`을 받아도 DB는 빌드 서버용 규칙에서 예전 `10.20.0.58`을 허용한다. 빌드 서버 쪽에는 두 DB 서브넷으로 가는 경로도 빠져 있었다. | 새 IP를 읽어 DB 보안 그룹과 응답 경로에 `10.20.0.61/32`를 넣는다. 빌드 서버 쪽에는 두 DB 서브넷으로 가는 경로가 생긴다. 요청과 응답이 모두 두 VPC 사이의 사설 연결을 탄다. |
| Grafana | 코드에 적힌 `10.20.0.20`을 요청했다. 기존 PROD에서 쓰는 주소와 달랐다. | 기존 PROD 설정은 `10.20.0.9`를 요청한다. 새 서버를 만들 때 이 IP가 비어 있어야 하며, 최초 설치 스크립트가 실행된다. 같은 IP를 써도 이전 디스크 내용은 돌아오지 않는다. |
| RDS 데이터 | 새 DB 생성 시 `restore_snapshot_identifier`를 지정해야 해당 백업의 데이터로 시작했다. | 복원 방식은 같다. 이번 변경은 삭제 시 **남길** 백업 이름을 선택하게 한다. 다음 apply에서 그 백업으로 복구하려면 **읽을** 백업을 `restore_snapshot_identifier`로 지정해야 한다. 생략하면 이전 진료 데이터가 자동으로 채워지지 않는다. |
| 도메인·정적 버킷·방화벽·Azure DR IP | 다른 고객에게 배포하려면 각 모듈에서 기존 PROD 값을 찾아 바꿔야 했다. | 사이트별 입력 파일 한 곳에서 지정한다. 서울 PROD 값은 자동으로 읽히므로 KDT5는 자기 설정으로 덮어써야 한다. 대상 도메인의 공개 DNS 영역이 있어야 하며, 기존 방화벽을 가져오는 `existing_waf_import_id`도 대상 계정에 맞춰야 한다. 가져올 방화벽이 없으면 `null`을 쓴다. |
| 웹 파일 배포 | APP 저장소의 GitHub Actions에 S3 버킷명과 CloudFront 배포 ID가 직접 적혀 있었다. | Terraform이 현재 버킷명과 배포 ID를 AWS 설정 저장소(SSM)의 `/petclinic/prod/web-deploy`에 기록한다. APP 저장소의 GitHub Actions가 웹 배포 직전에 이 값을 읽도록 하는 변경은 [웹 배포 PR #7](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app/pull/7)에 있다. 두 변경을 반영하면 새 버킷에 웹 파일을 올리고 새 CloudFront의 캐시를 갱신할 수 있다. |
| EKS 배포 | 서브넷·IAM 역할·DB 접속 정보를 개별 출력에서 확인했다. | Terraform이 새 값을 `kubernetes_deploy` 출력에 모은다. Kubernetes 배포 설정에 이 값을 반영해 EKS의 WAS(백엔드)를 배포한다. |

사용자가 보호자 목록을 열면 **EKS에서 실행 중인 WAS(백엔드)가 운영 DB(RDS)에 접속해** 보호자 정보를 읽는다. 백업을 복원한 뒤에는 복구 스크립트가 관리 EC2를 통해 RDS의 데이터를 확인한다. 빌드 테스트는 GitHub 러너에서 임시 PostgreSQL을 사용한다. [WAS DB 접속 설정](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/fe8cd62d4653af58c6267b0c4bf8b70098f14734/apps/was/deployment.yaml#L81-L91) · [빌드 테스트용 DB](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app/blob/b541c61b1a2dbbef92a3149c332f723d4202599e/.github/workflows/was-build-image.yml#L111-L126) · [복구 스크립트](../.github/recovery/run.py) · [RDS 수신 규칙](../infra/envs/aws-prod/seoul-vpc1-service/rds-security-groups.tf)

빌드 서버 예시에서 `/32`는 IP 한 개만 허용한다는 뜻이다. 아래 세 줄은 루트가 서버 IP를 읽어 DB 쪽 설정에 전달하는 흐름이다. [루트 모듈](../infra/envs/aws-prod/main.tf) · [DB 보안 그룹](../infra/envs/aws-prod/seoul-vpc1-service/rds-security-groups.tf) · [DB 응답 경로](../infra/envs/aws-prod/seoul-vpc1-service/main.tf)

```hcl
# 기존 DB 보안 그룹. 새 서버가 .61을 받아도 접속 허용 대상은 .58이다.
cidr_ipv4 = "10.20.0.58/32"

# 변경 후 루트. 빌드 EC2가 .61을 받으면 DB 모듈에 "10.20.0.61/32"를 전달한다.
build_host_cidr = "${module.seoul_vpc2.build_private_ip}/32"

# 변경 후 DB 보안 그룹. 전달받은 주소로 PostgreSQL 접속을 허용한다.
cidr_ipv4 = var.build_host_cidr
```

기존 PROD의 데이터까지 되살리는 절차는 복구 가이드에서 확인할 수 있다. 인프라를 만들기 전 복구점을 확인하고, 복구 뒤에는 웹 화면과 보호자 데이터까지 검사한다. [운영 복구 절차와 보존 범위](aws-recovery.md)

## 반영 순서

1. 계정과 backend를 먼저 대조한다. 현재 PROD의 계정은 `723926525504`이고 workload key는 `petclinic/aws-prod/terraform.tfstate`다. 운영 입력에는 기존 AZ 순서·관리자·트래픽 플래그를 유지한다.
2. bootstrap의 `web_deploy_role_arn`에 APP 저장소의 GitHub Actions가 웹 배포에 사용하는 IAM 역할의 ARN을 넣고 bootstrap plan을 검토한다. PR Plan 역할이 해당 인라인 정책과 비밀이 없는 SSM 파라미터를 읽게 된다.
3. workload plan에서 Grafana 교체나 기존 리소스 삭제가 있는지 확인한다. 이 코드에서 의도한 생성은 웹 배포용 SSM 파라미터와 IAM 인라인 정책이고, 네트워크 변경은 빌드·DB 서브넷의 라우팅 테이블이다. 추가 변경이 있다면 실제 운영값과 차이를 확인한 뒤 적용한다.
4. 승인된 운영 배포로 SSM 항목과 읽기 권한을 먼저 만든다. APP 저장소의 GitHub Actions 환경(`s3-deploy`)에 `WEB_DEPLOY_PARAMETER=/petclinic/prod/web-deploy`를 설정하고 웹 배포 변경을 반영한다. 다음 웹 배포부터 GitHub Actions가 해당 경로에서 버킷명과 CloudFront ID를 읽는다.
5. EKS에 WAS를 배포할 때는 `terraform output -json kubernetes_deploy`로 DB 주소와 서브넷 등 Kubernetes 배포 설정에 넣을 값을 확인한다.

이 PR의 검증 범위는 기존 PROD의 인프라 변경 계획이다. 빈 계정 설치, 운영 전체 해체, 백업에서의 실제 데이터 복원은 별도 리허설 대상이다.
