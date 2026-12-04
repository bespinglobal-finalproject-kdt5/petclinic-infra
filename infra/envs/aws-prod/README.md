# AWS 운영 환경

[기존 PROD 반영 순서와 변경 전후 비교](../../../docs/고객사-PROD-재구축.md)


`infra/envs/aws-prod/`는 서울 리소스 및 글로벌 서비스를 함께 관리하는 Terraform 루트다. 운영 state는 서울 S3 버킷 `petclinic-prod-tfstate-seoul`의 `petclinic/aws-prod/terraform.tfstate`에 저장하며 S3 잠금 파일을 사용한다. [루트 모듈 연결](main.tf) · [backend 설정](backend.tf) · [state 접근과 복구](../../STATE.md)

## 모듈 구성

각 모듈은 사용하는 조회를 자체 `data.tf`에 모은다. 루트는 기존 Route 53 공개 호스팅 영역을 조회해 CloudFront 모듈로 import한다. 모듈의 A·AAAA 별칭과 ACM 검증 CNAME은 이 영역을 직접 참조한다. [루트 조회](data.tf) · [CloudFront 정책·ALB·원본 IP 대역 목록](cloudfront/data.tf) · [EKS 네트워크·OIDC](eks/data.tf) · [관리 VPC의 Ubuntu AMI](seoul-vpc2-management/data.tf) · [영역 import](imports.tf) · [루트 출력](outputs.tf)

| 하위 모듈 | 관리하는 자원 |
|---|---|
| [seoul_vpc1](seoul-vpc1-service/main.tf) | 서울 서비스 VPC, 앱·DB·퍼블릭 서브넷 각 2개, IGW·NAT, 피어링 반환 경로, [Azure DR용 NLB와 보안 규칙](seoul-vpc1-service/azure-dr-nlb.tf), [Multi-AZ RDS PostgreSQL](seoul-vpc1-service/rds-database.tf) |
| [seoul_vpc2](seoul-vpc2-management/main.tf) | 서울 관리 VPC와 두 서브넷, 관리 IGW·NAT, 빌드·관리 EC2, SSM 엔드포인트. [EC2 모듈 연결](seoul-vpc2-management/servers.tf) |
| [connectivity](connectivity/) | 서울 VPC 간 피어링과 양방향 DNS 해석 옵션, 관리 EC2·EKS·RDS 간 보안 그룹 규칙 |
| [eks](eks/cluster.tf) | 비공개 EKS 클러스터, 관리형 노드 그룹, EKS 애드온, 관리자 접근 권한, 컨트롤러 IAM 역할 |
| [cloudfront](cloudfront/cloudfront.tf) | Route 53, CloudFront용 미국 동부 ACM 인증서, ALB용 서울 ACM 인증서, CloudFront 배포 및 선택적 VPC Origin |

기존 서울 운영 state를 사용하는 배포 담당자는 모듈 분리 전 주소가 남아 있는지 확인한다. 아래 state 관리 문서의 주소표로 이전한 뒤 전체 plan에서 AWS 리소스 생성·변경·삭제가 각각 0건인지 확인한다. [서울 운영 state 주소 이전](../../STATE.md#서울-모듈-주소-이전)

`connectivity` 모듈은 관리 EC2에서 피어링을 거쳐 EKS API(TCP 443)와 RDS(TCP 5432)로 가는 규칙을 연결한다. 같은 서비스 VPC 안에서 RDS로 접속하는 EKS 워크로드에는 EKS 클러스터 보안 그룹을 출발지로 허용한다. [모듈 간 보안 그룹 규칙](connectivity/security-groups.tf) · [관리 역할의 EKS 권한](management-access.tf) · [서브넷별 경로](SUBNET-RULES.md)

## 운영 입력과 출력

새 체크아웃은 이 디렉터리에서 `cp terraform.tfvars.example terraform.tfvars`로 시작한다. 계정 ID를 운영값으로 바꾸고 노드·애드온 버전을 확인한다. 승인된 EKS 관리자 ARN 목록은 로컬 `terraform.tfvars` 또는 기존 `terraform.tfvars.json`에 `admin_principal_arns`로 지정한다. Git에는 예시 파일만 포함한다. [입력 예시](terraform.tfvars.example)

| 입력 | 값 |
|---|---|
| `aws_account_id` | 승인된 운영 AWS 계정의 12자리 ID |
| `aws_region` | `ap-northeast-2` |
| `availability_zones` | 서로 다른 서울 표준 AZ 2개. 운영 순서는 2a, 2c이며 관리 VPC의 두 서브넷은 첫 번째 AZ를 사용한다. |
| `node_release_version`, `addon_versions` | 필수 입력. 서울에서 사용할 노드 AMI 릴리스와 `vpc-cni`, `coredns`, `kube-proxy`, `metrics-server`의 빌드 버전을 지정한다. |
| `cluster_name`, `kubernetes_version`, `node_instance_type`, `node_scaling` | 기본값은 `petclinic-prod-eks`, Kubernetes 1.36, `t3.medium`, 최소 2·희망 2·최대 4대다. |
| `admin_principal_arns` | 필수 입력. 운영자가 관리할 IAM 사용자·역할 ARN 목록이다. 관리 EC2 역할은 루트가 자동으로 추가한다. |
| `db_master_password` | RDS 마스터 계정의 비밀번호 입력. DB 모듈의 쓰기 전용 인수로 전달한다. |
| `eks_alb_arn` | 내부 ALB의 ARN. 지정하면 해당 ALB용 HTTPS VPC Origin을 준비한다. 기본값은 `null`이다. |
| `cloudfront_enabled` | 운영 루트의 기본값은 `true`다. `true`이면 클러스터·Gateway 태그로 찾은 내부 ALB를 사용한다. |

| 작업 | 루트 출력 |
|---|---|
| 서비스 VPC 조회 및 EKS·DB 서브넷 전달 | `service_vpc_id`, `app_subnet_ids`, `db_subnet_ids`, `public_subnet_ids` |
| 관리 VPC 및 두 서브넷 조회 | `management_vpc_id`, `management_subnet_id`(프라이빗), `management_public_subnet_id`(퍼블릭) |
| EKS 관리 ALB의 HTTPS 443 인증서 | `seoul_alb_certificate_arn` |
| EKS 클러스터 이름, 관리 역할과 컨트롤러 IAM 역할 확인 | `eks_manual_values` |
| SSM 접속 대상 조회 | `build_instance_id`, `management_instance_id` |
| 서비스 진입점 조회 | `public_url`, `cloudfront_distribution_id`, `cloudfront_domain_name`, ALB 연결 후 `internal_alb_dns_name` |

`terraform output`은 운영 state에 반영된 값을 읽는다. 저장소 루트에서 `terraform -chdir=infra/envs/aws-prod output -json app_subnet_ids`를 실행하면 두 앱 서브넷 ID를 AZ 입력 순서대로 얻는다. EKS 모듈은 이 서브넷을 입력받고, 서비스 VPC 모듈은 두 DB 서브넷으로 RDS 서브넷 그룹을 구성한다. [입력 검증](variables.tf) · [루트 출력](outputs.tf) · [DB 서브넷 그룹](seoul-vpc1-service/rds-subnets-group.tf)

## 서비스 진입점과 CloudFront 전환

11월 28일 기준 공개 ALB의 HTTP 80과 내부 ALB의 HTTPS 443 대상 그룹은 모두 정상이다. Route 53의 `mission-critical.site` A·AAAA 별칭은 CloudFront를 가리킨다. [Route 53](cloudfront/dns.tf)

11월 30일 공개 전환 후 요청은 Route 53 → CloudFront → HTTPS VPC Origin → 기존 EKS 내부 ALB로 전달된다. `cloudfront_enabled = true`일 때 웹과 API 경로 모두 `Managed-AllViewer`로 서비스 도메인의 Host 헤더를 전달한다. 전환 후 `https://mission-critical.site/`에서 PetClinic HTML을, `/petclinic/api/vets`에서 JSON을 각각 HTTP 200으로 확인했다. [배포 설정](cloudfront/cloudfront.tf) · [VPC Origin](cloudfront/vpc-origin.tf)

운영에서는 로컬 tfvars의 기존 `eks_alb_arn`을 유지한다. 새 환경에서 내부 ALB를 만들기 전에는 `cloudfront_enabled = false`로 지정하고 ARN을 생략한다. ALB가 준비되면 ARN을 입력해 비활성 상태에서 VPC Origin을 먼저 준비할 수 있다. 공개 전환 시에는 같은 ARN을 유지하고 `cloudfront_enabled = true`로 설정한다. 서비스 전체를 삭제하면 공개 DNS 영역, 서울 ALB 인증서, 미국 동부 뷰어 인증서와 공통 검증 CNAME도 삭제 대상이다. 새 영역을 만들면 도메인 등록처 또는 상위 DNS에서 새 네임서버로 위임해야 인증서 검증이 끝난다. [인증서](cloudfront/acm.tf) · [운영 변수 예시](terraform.tfvars.example)

### 정적 파일을 S3로 전환하는 순서

운영 입력은 `serve_static_from_s3 = true`를 사용한다. 저장소의 변수 기본값은 `false`이므로 새 환경에서는 파일을 준비한 뒤 전환할 수 있다. 운영 설정에서 HTML과 API는 내부 ALB가, 아래 다섯 패턴의 정적 파일은 CloudFront가 OAC로 읽는 비공개 S3 버킷이 제공한다.

1. 기본값 `serve_static_from_s3 = false`로 비공개 버킷, OAC, 버킷 정책을 준비한다. 웹과 API 요청은 기존 내부 ALB가 처리한다.
2. 현재 EKS에서 서비스하는 웹 이미지와 **같은 릴리스**의 정적 파일을 `terraform output -raw static_bucket_name`으로 확인한 버킷에 올린다. URL과 S3 객체 키를 맞추고, 배포 산출물 목록과 객체의 내용·Content-Type을 대조한다. 초기 HTML이 참조하는 JS·CSS 외에 지연 로딩 청크와 미디어도 포함한다.
3. 확인 후 운영 입력에 `serve_static_from_s3 = true`를 지정하고 plan을 검토한다. 전환하면 `/assets/*`, `/media/*`, `/*.js`, `/*.css`, `/favicon.ico`만 S3로 향한다. 우선순위가 높은 `/petclinic/api/*`와 기본 경로(HTML)는 내부 ALB를 유지한다. 배포 후 서비스 도메인에서 실제 JS·CSS의 상태·Content-Type과 API 응답을 확인한다.
4. 새 웹 릴리스도 정적 파일을 먼저 업로드하고 HTML을 배포한다. 문제가 생기면 `false`로 되돌려 적용하고, 필요하면 전환 경로의 CloudFront 캐시를 무효화한 뒤 확인한다.

## Azure DR에서 RDS로 가는 경로

공개 `AWS-Azure` NLB는 서비스 VPC의 두 퍼블릭 서브넷에 걸쳐 있으며 교차 영역 로드 밸런싱을 사용한다. NLB 보안 그룹은 Azure NAT의 고정 IPv4 하나에서 오는 TCP 5432를 허용한다. RDS 보안 그룹은 NLB 보안 그룹에서 오는 같은 포트를 허용한다. 타깃 그룹은 TCP 상태 검사를 사용한다. [NLB와 보안 그룹](seoul-vpc1-service/azure-dr-nlb.tf)

NLB는 RDS 사설 IP를 등록한다. Terraform은 plan 시 주 DB의 AZ, DB 서브넷, 전용 보안 그룹을 기준으로 RDS 네트워크 인터페이스를 조회한다. RDS 장애 조치 후에는 `terraform plan`에서 등록 대상 변경을 확인하고 적용한 뒤 NLB 타깃의 `healthy` 상태와 Azure 쪽 접속을 확인한다. 장애 조치 자체가 Terraform 실행을 시작하지는 않는다.

EKS 모듈은 AL2023 x86_64 관리형 노드 그룹, EKS 애드온 4개, AWS Load Balancer Controller와 Cluster Autoscaler용 IAM 역할을 관리한다. Angular와 Spring REST 소스는 팀의 애플리케이션 저장소에 있다. [노드 그룹](eks/nodes.tf) · [애드온](eks/addons.tf) · [컨트롤러 IAM](eks/controllers.tf) · [애플리케이션 소스](https://github.com/bespinglobal-finalproject-kdt5/petclinic-eks-app)

## 서울 빌드·관리 서버

퍼블릭 빌드 EC2에는 EIP를 연결한다. 프라이빗 관리 EC2는 SSM 엔드포인트로 운영 세션을 열고, 서비스 VPC 피어링으로 EKS API와 PostgreSQL에 접근한다. [서버별 사양·보안 그룹·SSM 접속 명령](seoul-vpc2-management/README.md)

## 검증과 배포

PR을 열면 Terraform 1.12.2로 `fmt`, `init -backend=false`, `validate`, AWS mock 테스트를 실행한다. 실제 운영 plan은 승인된 AWS 프로필로 S3 backend를 초기화한 디렉터리에서 실행한다. 배포 담당자는 계획의 생성·변경·삭제 대상을 확인한 후 저장한 plan을 적용한다. [CI 정의](../../../.github/workflows/terraform-check.yml) · [운영 backend 연결 절차](../../STATE.md)

EKS 모듈 분리 이전 체크아웃을 갱신했다면 운영 루트에서 `terraform init`을 실행해 새 모듈 경로를 읽는다. `terraform state list module.eks`로 서울 운영 state에 기록된 EKS 주소를 확인할 수 있다. [운영 backend](backend.tf) · [이전 버전의 state 복구](../../STATE.md)

CloudFront 원본을 연결할 때는 서울 서비스 서브넷의 여유 IP, VPC Origin 할당량과 서비스 연결 역할 권한을 확인한다. DNS에는 이미 위임된 운영 영역을 사용한다. [도메인 import](imports.tf) · [ALB 인수 절차](SUBNET-RULES.md)

빌드 서버 추가와 피어링 복원 이전 배치도는 참고용으로 보존한다. 현재 라우팅은 서브넷 문서를 기준으로 확인한다. [이전 전체 배치도](../../../docs/architecture/awsdac/overview.png) · [이전 서울 서비스망](../../../docs/architecture/awsdac/seoul-network.png) · [현재 서브넷과 라우팅](SUBNET-RULES.md)

### 새 계정 준비와 내부 ALB 교체

계정의 state 버킷과 GitHub Actions Plan 역할을 먼저 준비한다. [AWS 계정 초기 설정](../../bootstrap/aws/README.md)

EKS 컨트롤러가 내부 ALB를 재생성하면 ARN도 바뀐다. 공개 모드에서 Terraform은 클러스터 이름과 `petclinic/petclinic-internal` Gateway 태그로 ALB를 다시 찾고 내부용·서울 서비스 VPC인지 검증한다. 이 조회는 plan/apply 시 실행된다. CloudFront에서 기존 VPC origin이 이미 연결돼 있다면 연결 해제와 새 origin 배포 순서가 필요하다. 재배포 후에는 운영 도메인에서 웹 화면을 열고 보호자 조회 요청이 새 ALB를 거쳐 EKS의 WAS까지 도달하는지 확인한다. [PROD 재구축 안내](../../../docs/고객사-PROD-재구축.md)

### DNS·WAF 신규 생성과 기존 자원 인수

PROD state가 이미 관리하는 DNS·WAF는 입력 없이 기존 주소를 유지한다. 빈 환경에서도 두 import 입력을 비우면 새로 생성한다. 같은 도메인의 영역이 이미 위임돼 있고 현재 state에 없다면 기존 영역 ID를 `existing_zone_id`로 전달한다. 기존 WAF도 인수가 필요할 때만 `existing_waf_import_id`를 지정한다. 인수 완료 후 이 두 입력을 제거한다. 새 영역은 등록처 또는 상위 DNS에서 새 네임서버에 위임해야 인증서 검증이 완료된다.
