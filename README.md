# PetClinic 인프라

PetClinic의 공개 주소는 `mission-critical.site`다. CloudFront가 Angular 화면과 정적 파일을 비공개 S3에서 제공하고, 진료 API는 서울 EKS의 Spring 서비스로 보낸다. 진료 데이터는 서울 RDS PostgreSQL에 저장한다. Azure Korea Central의 재해복구(DR) 실습 환경은 Ubuntu VM과 PostgreSQL Flexible Server로 구성한다. [애플리케이션 저장소](https://github.com/bespinglobal-finalproject-kdt5/petclinic-eks-app)

## 운영 토폴로지

[![PetClinic 한 장 토폴로지. 브라우저에서 CloudFront를 거쳐 화면은 S3, API는 내부 ALB·EKS·RDS로 전달된다. Azure에서 서울 DB에 접속하는 경로는 NAT와 공개 NLB를 통과한다.](docs/architecture/current-topology.drawio.png)](docs/architecture/current-topology.drawio.png)

[원본 크기로 보기](docs/architecture/current-topology.drawio.png) · [편집용 draw.io](docs/architecture/current-topology.drawio) · [도면 해설과 확인 근거](docs/architecture/current-topology.md)

### 사용자가 사이트를 열면

브라우저가 Route 53에서 도메인을 조회하고 CloudFront에 HTTPS로 접속한다. 배포에 연결된 AWS WAF의 기본 동작은 `Allow`이며, IP 평판·공통 규칙·알려진 악성 입력 규칙 그룹은 `Count`로 일치 건수를 집계한다. [DNS](infra/envs/aws-prod/cloudfront/dns.tf) · [WAF](infra/envs/aws-prod/cloudfront/waf.tf)

| 요청 예시 | 처리 경로 |
|---|---|
| `/`, `/petclinic` | CloudFront Function이 `/petclinic/`으로 302 응답을 반환한다. |
| `/petclinic/`, `/petclinic/owners` | Function이 조회할 경로를 `/index.html`로 바꾼다. CloudFront는 OAC로 서명해 비공개 S3에서 Angular 첫 화면을 읽는다. 브라우저 주소는 유지된다. |
| JS·CSS·이미지 등 파일 | 기본 원본인 S3에서 해당 경로의 객체를 읽어 캐시한다. 웹 배포 시 같은 릴리스의 파일을 먼저 업로드한 뒤 `index.html`을 배포한다. |
| `/petclinic/api`, `/petclinic/api/*` | 캐시를 끄고 HTTPS VPC Origin → 내부 ALB → EKS REST API로 보낸다. API는 RDS에 TCP 5432로 접속한다. |

2026년 12월 1일 운영 조회에서 CloudFront 배포 상태는 `Deployed`, 기본 원본은 `s3-static`이었다. 공개 도메인에서 `/`는 302, `/petclinic/`는 HTML 200, `/petclinic/api/vets`는 JSON 200을 반환했다. [CloudFront 동작](infra/envs/aws-prod/cloudfront/cloudfront.tf) · [SPA 경로 처리 함수](infra/envs/aws-prod/cloudfront/spa-rewrite.tf)

### 운영망과 DR 연결

| 영역 | 역할과 연결 |
|---|---|
| AWS 서울 서비스 VPC · `10.10.0.0/22` | 2a·2c의 앱 서브넷에 EKS 워커, DB 서브넷에 Multi-AZ RDS를 배치한다. Terraform에서 RDS의 `publicly_accessible`은 `false`다. apply 전에는 AWS 값이 아직 `true`다. 도면은 애플리케이션과 DR 연결이 사용하는 DB 접근 경로를 표시한다. 운영 조회에서 확인한 로드 밸런서는 웹 API용 내부 ALB와 Azure DB 접속용 공개 NLB다. |
| AWS 서울 관리 VPC · `10.20.0.0/24` | 빌드·관리·관측 EC2에 SSM으로 접속한다. 관리 EC2는 VPC 피어링으로 EKS 관리 API(443)와 RDS(5432)에 접근한다. 관측 서버 구성에는 Grafana·Prometheus·Loki가 있다. |
| Azure Korea Central VNet · `10.30.0.0/24` | Terraform은 Ubuntu 점프 VM, 사설 DNS, PostgreSQL Flexible Server, VPN Gateway용 `GatewaySubnet`(`10.30.0.96/27`)을 정의한다. 게이트웨이 리소스는 아직 없다. VM·DB 서브넷은 송신 NAT를 공유한다. 구독 host는 RDS writer 사설 IP다. `AWS-Azure` NLB는 코드와 AWS에서 빠졌다. DB 복제 상태와 사용자 트래픽 자동 전환은 별도 검증 대상이다. |
| RDS 자동 백업 | 코드 목표는 7일이다. 12월 1일 운영 조회에서 현재 보존 기간은 0일, 적용 대기값은 7일이었다. |

[관리망 피어링](infra/envs/aws-prod/connectivity/) · [관측 서버](infra/envs/aws-prod/seoul-vpc2-management/server/grafana.tf) · [서울 RDS](infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf) · [Azure DR VPN](infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn.tf) · [Azure DR](infra/envs/azure-dr/README.md)

### 로그와 감사

EKS 컨트롤 플레인 로그는 CloudWatch Logs에서 Lambda로 전달된다. Lambda는 Kubernetes 감사 스트림과 나머지 로그를 구분해 각각 Firehose를 통해 S3로 보낸다. RDS PostgreSQL의 오류·지연 로그와 pgAudit 로그는 CloudWatch 구독 필터에서 별도 Firehose로 전달한다. Lambda의 자체 실행 로그 보존 기간은 7일이다. CloudTrail의 관리 이벤트와 S3 객체 쓰기 이벤트는 전용 S3 버킷에 기록한다. [로그 구독과 보관](infra/envs/aws-prod/S3/archive.tf) · [감사 분류와 Lambda](infra/envs/aws-prod/S3/sql-audit.tf) · [CloudTrail](infra/envs/aws-prod/S3/audit.tf)

## Terraform 코드 위치

서울의 두 VPC, EKS, CloudFront는 하나의 운영 루트에서 연결한다. 모듈을 수정할 때도 `terraform plan`은 `infra/envs/aws-prod/`에서 실행한다. [모듈 연결](infra/envs/aws-prod/main.tf) · [서울 S3 backend](infra/envs/aws-prod/backend.tf)

| 변경할 대상 | 코드 위치 |
|---|---|
| 서비스 VPC·서브넷·NAT, RDS PostgreSQL | [seoul-vpc1-service/](infra/envs/aws-prod/seoul-vpc1-service/) |
| 관리 VPC, 빌드·관리·관측 EC2와 SSM | [seoul-vpc2-management/](infra/envs/aws-prod/seoul-vpc2-management/) |
| EKS 클러스터·노드·애드온, 컨트롤러 IAM | [eks/](infra/envs/aws-prod/eks/) |
| CloudFront·WAF·VPC Origin, 정적 S3·OAC, Route 53·ACM (`module.cloudfront`) | [cloudfront/](infra/envs/aws-prod/cloudfront/) |
| VPC 피어링, 관리 EC2 → EKS·RDS, EKS → RDS 보안 그룹 규칙 | [connectivity/](infra/envs/aws-prod/connectivity/) |
| 계정 초기 설정, GitHub OIDC·팀원용 plan 역할, AWS state 버킷 | [bootstrap/aws/](infra/bootstrap/aws/) · [Plan 역할 정책](infra/bootstrap/aws/policies.tf) |
| CloudTrail·CloudWatch·Lambda·Firehose·로그 S3 | [S3/](infra/envs/aws-prod/S3/) |
| Azure DR의 VM·VNet·사설 DB | [azure-dr/](infra/envs/azure-dr/) |

## 작업별 문서

GitHub Actions는 `main` 대상 PR에서 Terraform 형식과 구성을 검증하고 TFLint와 Checkov를 실행한다. AWS 워크로드 state는 서울 S3, Azure DR state는 Azure Blob에 저장한다. 운영 담당자는 병합된 `main`에서 해당 환경의 plan을 직접 검토하고 저장한 계획을 적용한다. 서브넷 ID는 운영 루트 출력에서, 리소스 역할은 `project`·`environment`·`component` 태그에서 확인한다. [PR 검사](.github/workflows/terraform-check.yml) · [배포 절차](infra/STATE.md)

| 작업 | 문서 |
|---|---|
| AWS 재구축과 진료 데이터 복원 | [RDS 최종 스냅샷 선택과 웹·WAS 재배포](docs/고객사-PROD-재구축.md) |
| AWS 모듈 찾기, EKS·DB 담당자에게 서브넷 전달, CloudFront 연결 | [AWS 운영 가이드](infra/envs/aws-prod/README.md) |
| 빌드 서버 또는 관리 서버에 SSM으로 접속 | [서울 VPC 2 서버 및 접속 명령](infra/envs/aws-prod/seoul-vpc2-management/README.md) |
| CIDR·라우팅·태그 확인 | [서브넷과 EKS 연결 규칙](infra/envs/aws-prod/SUBNET-RULES.md) · [서비스 VPC를 /22로 정한 근거](infra/NETWORK.md#cidr-선정-근거) · [공통 태그](infra/TAGS.md) |
| 로컬 검사, PR, 운영 state 처리 | [팀 작업 절차](CONTRIBUTING.md) · [Terraform CI](.github/workflows/terraform-check.yml) · [공유 state 운영 기준](infra/STATE.md) |
| Azure DR 및 후속 설계 | [Azure DR PoC와 팀 접근](infra/envs/azure-dr/README.md) · [정적 웹·로그용 S3 설계안](docs/architecture/planned-s3-storage.md) |
