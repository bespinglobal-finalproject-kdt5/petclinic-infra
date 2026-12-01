# PetClinic 인프라

PetClinic은 AWS 서울의 EKS에서 Angular 웹과 Spring REST API를 실행하고, 진료 데이터를 RDS PostgreSQL에 저장한다. 사용자는 `mission-critical.site` 하나로 접속한다. CloudFront는 요청 경로에 따라 내부 ALB 또는 비공개 S3 버킷을 원본으로 선택한다. Azure Korea Central에는 VM 기반 재해복구(DR) 실습 환경을 별도 Terraform 루트로 정의한다. [애플리케이션 저장소](https://github.com/bespinglobal-finalproject-kdt5/petclinic-eks-app)

## 운영 토폴로지

[![PetClinic 토폴로지. CloudFront에서 정적 파일은 S3로, HTML과 API는 내부 ALB를 거쳐 EKS로 전달한다. Azure에서는 NAT와 서울 NLB를 거쳐 RDS에 접속한다.](docs/architecture/current-topology.drawio.png)](docs/architecture/current-topology.drawio.png)

[원본 크기로 보기](docs/architecture/current-topology.drawio.png) · [편집용 draw.io](docs/architecture/current-topology.drawio) · [11월 25일 배치 기록](docs/architecture/production-topology.md)

### 사용자가 사이트를 열면

브라우저는 Route 53에서 CloudFront 주소를 조회하고 HTTPS로 접속한다. CloudFront에 연결된 AWS WAF는 IP 평판, 공통 규칙, 알려진 악성 입력 규칙 그룹의 일치를 `Count`로 집계한다. 기본 동작은 `Allow`다. [DNS](infra/envs/aws-prod/cloudfront/dns.tf) · [WAF 규칙](infra/envs/aws-prod/cloudfront/waf.tf)

| 브라우저 요청 | CloudFront가 사용하는 원본 | 처리 결과 |
|---|---|---|
| `/`, `/index.html` 등 기본 경로 | HTTPS VPC Origin → 내부 ALB → EKS 웹 | Angular의 첫 HTML을 반환한다. CloudFront 캐시는 꺼져 있다. |
| `/assets/*`, `/media/*`, `/*.js`, `/*.css`, `/favicon.ico` | 비공개 S3 | CloudFront가 OAC로 요청에 서명해 정적 파일을 읽고 캐시한다. |
| `/petclinic/api/*` | HTTPS VPC Origin → 내부 ALB → EKS REST API | Spring이 요청을 처리하고 필요한 데이터를 서울 RDS에서 읽거나 쓴다. CloudFront 캐시는 꺼져 있다. |

운영은 `serve_static_from_s3 = true`를 사용한다. 웹을 새로 배포할 때 같은 릴리스의 정적 파일을 먼저 S3에 올려야 새 HTML이 참조하는 파일을 받을 수 있다. 12월 1일 공개 도메인 점검에서 `/`는 HTTP 200과 `text/html`, `/petclinic/api/vets`는 HTTP 200과 `application/json`을 반환했다. [경로별 캐시 동작](infra/envs/aws-prod/cloudfront/cloudfront.tf) · [정적 파일 전환·복구 절차](infra/envs/aws-prod/README.md#정적-파일을-s3로-전환하는-순서)

### 운영망과 DR 연결

| 영역 | 역할과 연결 |
|---|---|
| AWS 서울 서비스 VPC · `10.10.0.0/22` | 2a·2c에 퍼블릭·앱·DB 서브넷을 둔다. 앱 서브넷의 EKS와 DB 서브넷의 Multi-AZ RDS가 운영 요청을 처리한다. 11월 28일 관측된 공개 HTTP ALB는 별도 진입점이며, 운영 도메인의 CloudFront 원본은 내부 HTTPS ALB다. |
| AWS 서울 관리 VPC · `10.20.0.0/24` | 퍼블릭 빌드 EC2, 프라이빗 관리 EC2와 관측용 EC2를 둔다. 운영자는 SSM으로 접속한다. 관리 EC2는 VPC 피어링을 통해 EKS 관리 API(443)와 RDS(5432)에 접근한다. 관측 서버 구성에는 Grafana·Prometheus·Loki가 포함된다. |
| Azure Korea Central · `10.30.0.0/25` | Terraform이 Ubuntu VM과 사설 PostgreSQL Flexible Server를 정의한다. VM은 사설 DNS로 Azure DB에 접속한다. 서울 DB로 향하는 연결은 Azure NAT의 고정 IP → AWS 공개 NLB → RDS 주 인스턴스의 사설 IP(TCP 5432) 순서다. DB 복제 가동 여부와 사용자 트래픽의 자동 DR 전환은 별도 검증 대상이다. |
| 백업 및 Terraform state | 서울 RDS 자동 백업의 코드 설정은 7일이다. 11월 30일 조회에서는 0일에서 7일로 변경 대기 중이었다. AWS 운영 state는 서울 S3에, Azure DR state는 전용 Blob 컨테이너에 보관한다. |

[관리망 피어링](infra/envs/aws-prod/connectivity/) · [관측 서버](infra/envs/aws-prod/seoul-vpc2-management/server/grafana.tf) · [서울 RDS](infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf) · [Azure 접속용 NLB](infra/envs/aws-prod/seoul-vpc1-service/azure-dr-nlb.tf) · [Azure DR 구성](infra/envs/azure-dr/README.md)

## Terraform 코드 위치

서울의 두 VPC, EKS, CloudFront는 하나의 운영 루트에서 연결한다. 모듈을 수정할 때도 `terraform plan`은 `infra/envs/aws-prod/`에서 실행한다. [모듈 연결](infra/envs/aws-prod/main.tf) · [서울 S3 backend](infra/envs/aws-prod/backend.tf)

| 변경할 대상 | 코드 위치 |
|---|---|
| 서비스 VPC·서브넷·NAT, RDS PostgreSQL | [seoul-vpc1-service/](infra/envs/aws-prod/seoul-vpc1-service/) |
| 관리 VPC, 빌드·관리·관측 EC2와 SSM | [seoul-vpc2-management/](infra/envs/aws-prod/seoul-vpc2-management/) |
| EKS 클러스터·노드·애드온, 컨트롤러 IAM | [eks/](infra/envs/aws-prod/eks/) |
| CloudFront·WAF·VPC Origin, 정적 S3·OAC, Route 53·ACM (`module.cloudfront`) | [cloudfront/](infra/envs/aws-prod/cloudfront/) |
| VPC 피어링, 관리 EC2 → EKS·RDS, EKS → RDS 보안 그룹 규칙 | [connectivity/](infra/envs/aws-prod/connectivity/) |
| Azure DR의 VM·VNet·사설 DB | [azure-dr/](infra/envs/azure-dr/) |

## 작업별 문서

GitHub Actions는 `main` 대상 PR에서 Terraform 포맷·유효성·mock 테스트를 검사한다. 운영 담당자는 병합된 `main`에서 검토한 plan을 적용한다. 서브넷 ID는 운영 루트 출력에서, 리소스 역할은 `project`·`environment`·`component` 태그에서 확인한다.

| 작업 | 문서 |
|---|---|
| AWS 모듈 찾기, EKS·DB 담당자에게 서브넷 전달, CloudFront 연결 | [AWS 운영 가이드](infra/envs/aws-prod/README.md) |
| 빌드 서버 또는 관리 서버에 SSM으로 접속 | [서울 VPC 2 서버 및 접속 명령](infra/envs/aws-prod/seoul-vpc2-management/README.md) |
| CIDR·라우팅·태그 확인 | [서브넷과 EKS 연결 규칙](infra/envs/aws-prod/SUBNET-RULES.md) · [서비스 VPC를 /22로 정한 근거](infra/NETWORK.md#cidr-선정-근거) · [공통 태그](infra/TAGS.md) |
| 로컬 검사, PR, 운영 state 처리 | [팀 작업 절차](CONTRIBUTING.md) · [Terraform CI](.github/workflows/terraform-check.yml) · [공유 state 운영 기준](infra/STATE.md) |
| Azure DR 및 후속 설계 | [Azure DR PoC와 팀 접근](infra/envs/azure-dr/README.md) · [정적 웹·로그용 S3 설계안](docs/architecture/planned-s3-storage.md) |
