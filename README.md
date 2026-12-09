# PetClinic 인프라

PetClinic의 웹 주소는 `mission-critical.site`다. AWS 서울 환경에서 CloudFront는 Angular 화면과 정적 파일을 비공개 S3에서 제공하고, 진료 API 요청은 내부 로드 밸런서를 통해 EKS의 Spring WAS로 전달한다. 진료 기록은 RDS PostgreSQL에 저장한다. Azure Korea Central에는 별도의 PostgreSQL과 가상 네트워크를 두어 재해복구(DR)를 준비한다.

이 저장소는 Terraform으로 인프라를 관리한다. 웹 파일을 빌드해 S3에 올리는 코드는 [petclinic-app](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app), EKS에 배포할 워크로드 정의는 [kubernetes](https://github.com/bespinglobal-finalproject-kdt5/kubernetes)에서 관리한다.

## 운영 토폴로지

[![PetClinic의 CloudFront 웹·API 분기, WAS의 DB 연결 방식, Azure DR 서브넷에서 서울 RDS로 향하는 VPN 경로](docs/architecture/current-topology.drawio.png)](docs/architecture/current-topology.drawio.png)

[도면 해설과 코드 근거](docs/architecture/current-topology.md) · [편집용 draw.io 원본](docs/architecture/current-topology.drawio)

## 사용자가 사이트를 열면

| 요청 | PROD 구성에서 처리하는 방법 |
|---|---|
| 첫 화면과 화면 새로고침 | Route 53이 CloudFront로 안내한다. CloudFront Function은 `/`와 `/petclinic`을 `/petclinic/`으로 보내고, `/petclinic/owners` 같은 화면 경로에는 S3의 `index.html`을 제공한다. |
| JS·CSS·이미지 | CloudFront가 지정된 배포의 권한(OAC)으로 S3 객체를 읽는다. 브라우저는 CloudFront 주소로 파일을 받는다. |
| `/petclinic/api` 및 하위 경로 | 캐시를 끄고 HTTPS VPC Origin → 내부 ALB → EKS의 WAS로 전달한다. CloudFront에 연결된 WAF는 코드에 정의된 세 관리형 규칙 그룹의 일치 건수를 집계한다. |

[CloudFront 원본과 경로](infra/envs/aws-prod/cloudfront/cloudfront.tf) · [화면 경로 처리](infra/envs/aws-prod/cloudfront/spa-rewrite.tf) · [WAF 규칙](infra/envs/aws-prod/cloudfront/waf.tf)

### WAS가 DB에 연결하는 방법

`main`은 EKS의 WAS가 IAM 토큰과 TLS로 `db-proxy`에 접속하는 데 필요한 역할과 보안 그룹을 정의한다. Proxy는 Secrets Manager의 `petclinic/prod/db/app`에서 `petclinic_app` 자격 증명을 읽어 실제 DB에 로그인한다. Terraform은 Secret을 만들고 DB 담당자가 실제 계정 정보를 등록한다. [Proxy 설정](infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf) · [Secret과 Proxy 역할](infra/envs/aws-prod/seoul-vpc1-service/rds-proxy-iam.tf) · [WAS 접속 권한](infra/envs/aws-prod/rds-proxy-access.tf)

**Proxy를 만들었다고 WAS의 접속 주소까지 바뀌지는 않는다.** Kubernetes 배포용 SSM의 `db/host`는 현재 코드에서 RDS 인스턴스 주소를 받는다. WAS를 전환할 때는 DB 담당자가 Proxy 대상 상태 `AVAILABLE`을 확인하고, Kubernetes 담당자가 WAS의 접속 주소와 IAM 인증 설정을 확인한 뒤 진료 API를 검증한다. **2026년 12월 8일 PROD 적용 직후**에는 Proxy가 생성됐지만 등록된 자격 증명이 없어 대상 상태가 `UNAVAILABLE / AUTH_FAILURE`였다. [SSM에 기록하는 값](infra/envs/aws-prod/kubernetes-parameters.tf) · [DB 주소의 출처](infra/envs/aws-prod/outputs.tf)

## AWS와 Azure가 연결되는 경로

AWS 서울 서비스 VPC에는 EKS와 사설 Multi-AZ RDS가 있고, 관리 VPC에는 빌드·관리·Grafana EC2가 있다. 관리 EC2는 VPC 피어링을 통해 사설 EKS API와 DB에 접근한다. EKS는 `app`과 Ubuntu 기반 `app-m7i-ubuntu` 노드 그룹을 정의한다. [VPC 간 연결](infra/envs/aws-prod/connectivity/) · [EKS 노드 그룹](infra/envs/aws-prod/eks/nodes.tf) · [서울 RDS](infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf)

Azure DR에서 서울 DB로 향하는 경로는 **Azure PostgreSQL 서브넷 → Azure VPN Gateway → 사이트 간 VPN → 서울 RDS 사설 주소**다. AWS는 Azure 게이트웨이의 공인 IP를 입력받으면 VPN 연결을 만들고, Azure는 AWS 1번 터널 주소와 공유 키를 사용해 연결한다. 이 코드는 네트워크 경로를 준비한다. 진료 데이터 복제와 장애 전환은 Azure에서 최근 진료 기록을 실제로 조회해 별도로 검증해야 한다. [AWS 측 VPN](infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn.tf) · [Azure 측 VPN](infra/envs/azure-dr/vpn.tf) · [Azure DB 서브넷 경로](infra/envs/azure-dr/db-route.tf)


## Terraform을 어느 폴더에서 실행하나

state는 Terraform 코드의 자원과 실제 클라우드 자원을 연결하는 기록이다. 저장소 루트에서 작업 대상에 맞는 폴더를 고른다.

| 작업 | 실행 폴더 | state가 있는 곳 |
|---|---|---|
| 계정 초기 설정, state 버킷, GitHub OIDC, 팀원용 plan 역할 | [infra/bootstrap/aws](infra/bootstrap/aws/README.md) | 서울 S3의 `petclinic/bootstrap/terraform.tfstate` |
| AWS 서비스 VPC, EKS, RDS, CloudFront, IAM·로그 | [infra/envs/aws-prod](infra/envs/aws-prod/README.md) | 서울 S3의 `petclinic/aws-prod/terraform.tfstate` |
| 기존 EKS의 Argo CD Helm 릴리스 | [infra/envs/argocd](infra/envs/argocd/README.md) | 서울 S3의 `petclinic/argocd/terraform.tfstate`. 실행 위치에서 사설 EKS API에 접근할 수 있어야 한다. |
| Azure DR의 VNet, VPN, VM, PostgreSQL과 모니터링 | [infra/envs/azure-dr](infra/envs/azure-dr/README.md) | Azure Storage 계정 `stpetclinicdrtfstate`의 `tfstate` 컨테이너 안 `petclinic/azure-dr/terraform.tfstate` |

AWS의 세 파일은 `petclinic-prod-tfstate-seoul` 버킷에서 경로를 나눠 사용한다. Azure 담당자는 Entra ID로 Azure Blob에 접근한다. 이렇게 분리하면 서울 S3에 접속하지 못해도 Azure DR의 관리 기록을 읽을 수 있다. AWS와 Azure state는 서로 복사할 필요가 없다. [AWS backend](infra/envs/aws-prod/backend.tf) · [Azure backend](infra/envs/azure-dr/backend.tf)

### 팀원이 AWS PROD 변경을 확인할 때

Terraform CLI **1.12.2**를 사용한다. 아래 명령은 저장소 루트에서 실행한다. 먼저 본인 AWS 로그인과 팀원용 역할 프로필을 준비한다. `get-caller-identity` 결과의 계정이 서울 PROD이고 ARN에 `assumed-role/petclinic-team-terraform-plan/`이 있는지 확인한 뒤 진행한다. [개인 로그인 및 역할 프로필 설정](infra/bootstrap/aws/README.md)

```bash
export AWS_PROFILE=petclinic-prod-plan
aws sts get-caller-identity
```

```bash
umask 077
aws s3 cp s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json infra/envs/aws-prod/terraform.tfvars.json &&
terraform -chdir=infra/envs/aws-prod init -lockfile=readonly &&
terraform -chdir=infra/envs/aws-prod plan -lock-timeout=2m
```

내려받는 `terraform.tfvars.json`은 운영 입력값이다. Terraform이 해당 폴더에서 자동으로 읽고, state는 backend를 통해 별도로 가져온다. 실제 입력 파일과 저장한 plan에는 민감한 값이 포함될 수 있어 Git에서 제외한다. 팀원은 plan을 확인하고 실제 변경은 배포 담당자가 검토한 계획으로 적용한다. [공유 state 운영 절차](infra/STATE.md) · [재구축 가이드](docs/고객사-PROD-재구축.md)

## 배포와 운영 점검

- **웹 재배포** — 인프라를 재생성한 뒤 `terraform -chdir=infra/envs/aws-prod output -json web_deploy`로 버킷과 CloudFront 배포 ID를 확인한다. 웹 배포 담당자는 petclinic-app의 `s3-deploy` 환경 변수 `WEB_DEPLOY_TARGET`을 이 값에 맞춘다. [배포 출력](infra/envs/aws-prod/outputs.tf) · [웹 배포 역할](infra/envs/aws-prod/github-web-deploy.tf)
- **EKS 재배포** — 서비스 Terraform은 클러스터 이름, 서브넷, 관리 EC2 ID 등을 `/petclinic/prod/kubernetes/` 아래 SSM Parameter Store에 기록한다. 재구축 후 배포 작업이 같은 이름으로 새 값을 조회할 수 있다. [항목 목록과 담당자](docs/kubernetes-ssm.md)
- **DB와 Proxy 관측** — `main`은 Proxy 디버그 로그를 켜고 Grafana 대시보드에서 `ProxyName` 기준으로 연결 지표를 조회한다. EKS·RDS 로그 보관은 CloudWatch, Lambda와 Firehose, S3 구성에서 확인한다. [Proxy 로그 설정](infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf) · [Grafana 대시보드](infra/envs/aws-prod/RDS-cloud-log/petclinic-overview.json) · [로그 보관](infra/envs/aws-prod/S3/)
- **감사 기록** — CloudTrail 관리 이벤트에는 Secrets Manager의 `GetSecretValue` 호출이 포함된다. S3 객체용 선택자는 쓰기 이벤트를 수집한다. 현재 코드로는 state나 tfvars 다운로드(`GetObject`)를 이 트레일에서 추적할 수 없다. [CloudTrail 선택자](infra/envs/aws-prod/S3/audit.tf)
- **PR 검증** — GitHub Actions는 Terraform 1.12.2로 `fmt`, 원격 state 연결을 끈 `validate`, TFLint, Checkov를 실행한다. Checkov 발견 사항은 현재 `soft_fail`로 보고한다. 실제 PROD 변경 목록은 위의 팀원용 plan으로 확인한다. [CI 워크플로](.github/workflows/terraform-check.yml)
