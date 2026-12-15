# PetClinic 인프라

**평상시에는 AWS 서울에서 진료 서비스를 운영하고, 재해복구(DR)를 선언하면 담당자 승인에 따라 Azure Korea Central로 전환합니다.** 사용자는 두 환경에서 같은 주소 `mission-critical.site`에 접속합니다.

[요청 경로](#요청-경로) · [장애 전환과 복귀](#장애-전환과-복귀) · [모니터링](#모니터링) · [Terraform 실행 위치](#terraform-실행-위치) · [운영 plan](#운영-plan) · [재구축](#재구축)

[![평상시 CloudFront에서 웹은 S3로, API는 내부 ALB와 EKS, RDS Proxy로 분기합니다. 복구 전환 후에는 Azure Application Gateway, 서비스 VM, PostgreSQL로 연결됩니다.](docs/architecture/current-topology.drawio.png)](docs/architecture/current-topology.drawio.png)

[원본 크기로 보기](docs/architecture/current-topology.drawio.png) · [draw.io 편집 파일](docs/architecture/current-topology.drawio) · [도면 해설과 코드 근거](docs/architecture/current-topology.md)

> 2026-12-15 기준 [인프라 main #188](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/pull/188)과 두 연동 저장소의 코드를 대조한 구성도입니다. 현재 트래픽 위치, 실제 배포 버전, 복제 지연은 운영 환경에서 별도로 확인합니다.

## 요청 경로

예를 들어 접수 직원이 보호자 목록을 열면 브라우저는 먼저 화면 파일을 받고, 이어서 보호자 데이터를 요청합니다. 두 요청의 목적지가 달라서 **화면이 열려도 DB 조회는 실패할 수 있습니다.**

| 사용자가 하는 일 | AWS에서 처리하는 경로 | 문제가 생기면 먼저 볼 곳 |
|---|---|---|
| 첫 화면을 열거나 `/petclinic/owners`를 새로고침 | CloudFront Function이 화면 경로를 `index.html`로 바꿉니다. CloudFront가 비공개 S3에 서명한 요청을 보냅니다. | [화면 경로 처리](infra/envs/aws-prod/cloudfront/spa-rewrite.tf), 웹 파일과 캐시 |
| 보호자나 수의사 목록 조회 | `/petclinic/api`와 그 하위 요청은 캐시를 끄고 HTTPS VPC Origin → 내부 ALB → EKS의 WAS로 보냅니다. | [CloudFront 분기](infra/envs/aws-prod/cloudfront/cloudfront.tf), [Kubernetes HTTPRoute](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/networking/internal/gateway.yaml)와 정상 대상 수 |
| 진료 기록 읽기·저장 | WAS가 IAM 토큰과 TLS로 RDS Proxy에 연결합니다. Proxy는 Secrets Manager의 앱 계정으로 사설 PostgreSQL 16에 로그인합니다. | [WAS DB 설정](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/apps/was/db-config.yaml), [Proxy 대상과 인증](infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf) |

그림은 `serve_spa_from_s3 = true`인 웹 배포를 기준으로 합니다. 이 값의 기본값은 `false`입니다. [WAF](infra/envs/aws-prod/cloudfront/waf.tf)의 관리형 규칙 세 그룹은 일치한 요청을 집계하는 `Count` 모드입니다.

### 저장소별 배포 책임

| 저장소 | 맡은 일 | 재배포할 때 확인할 값 |
|---|---|---|
| [petclinic-infra](infra/envs/aws-prod/main.tf) | 네트워크, EKS, DB, CloudFront, 관제와 DR 실행 환경을 구성합니다. | [Terraform 출력](infra/envs/aws-prod/outputs.tf)과 [SSM Parameter Store](infra/envs/aws-prod/kubernetes-parameters.tf) |
| [petclinic-app 웹 배포 GitHub Actions](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app/blob/021186ed7b3e3ca5588621f03e3ba95efe07c7cd/.github/workflows/web-deploy-aws-s3.yml) | 웹 파일을 S3에 올리고 CloudFront 캐시를 갱신합니다. | `s3-deploy` 환경의 GitHub 변수 `WEB_DEPLOY_TARGET`을 `web_deploy` 출력과 맞춥니다. |
| [kubernetes 배포 스크립트](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/scripts/sync-infra-and-apply.sh) | Gateway, WAS, 서비스 계정과 컨트롤러 설정에 인프라 값을 반영합니다. | `/petclinic/prod/kubernetes/` 아래의 `db/proxy-host`, `db/proxy-user`, `workloads/was-role-arn` 등을 읽습니다. |

**DB 주소가 두 개 보이는 이유**는 접속 대상이 다르기 때문입니다. `db/host`는 RDS 인스턴스 주소이고 `db/proxy-host`는 EKS의 WAS가 사용하는 Proxy 주소입니다. [앱·관리자·복제용 Secret](infra/envs/aws-prod/seoul-vpc1-service/rds-credential-secrets.tf)은 각각 분리돼 있습니다. Terraform이 보관 항목을 만들면 DB 담당자가 실제 자격 증명을 등록하고 Proxy 대상이 `AVAILABLE`인지 확인합니다.

## 장애 전환과 복귀

평상시 Azure PostgreSQL의 구독이 사이트 간 VPN을 통해 서울 RDS에 접속합니다. **연결은 Azure에서 시작하고 진료 데이터는 AWS에서 Azure로 복제됩니다.** VPN이 연결돼 있어도 복제 상태와 데이터 일치 여부를 따로 확인해야 합니다.

[통합 전환 코드](infra/envs/aws-prod/dr-failover/)의 시작점은 미국 동부 버지니아 북부(`us-east-1`)의 `petclinic-dr-failover-start` Lambda입니다. 운영자가 DR을 선언하면 같은 이름의 Step Functions 실행이 단계별 결과와 승인을 관리합니다. Slack 경보 수신만으로 전환이 시작되지는 않습니다.

| 단계 | 진행 내용과 승인 기준 |
|---|---|
| 1. 기존 주소 보관 | Route 53의 A·AAAA 레코드를 백업하고 복구할 주소가 맞는지 확인합니다. [시작과 승인 절차](infra/envs/aws-prod/dr-failover/azure-preparation/ROUTE53-BACKUP.md) |
| 2. Azure 준비 | 서비스 VM을 시작하고 Application Gateway 구성을 확인합니다. 이때 사용자는 계속 AWS 주소를 받습니다. |
| 3. DB 전환 | AWS의 업무 계정 `petclinic_app` 로그인과 기존 세션을 차단하고 양쪽 업무 테이블을 비교합니다. 승인 후 Azure 구독을 멈추고 새 기록의 번호가 겹치지 않도록 시퀀스를 맞춥니다. [DB 전환 절차](infra/envs/aws-prod/dr-failover/db/README.md) |
| 4. 서비스 검사 | Azure WEB·WAS 기동을 승인합니다. Gateway의 백엔드 상태, 화면, `/readyz`, `/petclinic/api/vets` 읽기 결과를 확인합니다. |
| 5. 사용자 전환 | 담당자가 DNS 변경안을 승인하면 기존 별칭을 Azure 공인 IP의 A 레코드(TTL 60초)로 교체합니다. 전파 후 공개 DNS와 실제 HTTPS 연결을 확인합니다. [DNS 전환과 실패 대응](infra/envs/aws-prod/dr-failover/traffic-switch/README.md) |

**전환 중에는 AWS PROD의 일반 plan에서 DNS 변경을 반드시 확인하세요.** [Terraform의 평상시 A·AAAA 정의](infra/envs/aws-prod/cloudfront/dns.tf)는 CloudFront를 가리킵니다. Azure에서 진료 중에 이 설정을 다시 적용하면 사용자가 먼저 AWS로 돌아갈 수 있습니다.

서울 RDS에 접속할 수 없어 쓰기 차단이나 데이터 비교가 불가능하면 위 절차의 성공을 보장할 수 없습니다. 거부·시간 초과 시에도 앞서 실행된 작업은 자동으로 돌아가지 않습니다. [AWS 복귀 절차](docs/runbooks/dr-failback.md)에 따라 Azure에서 새로 입력한 진료 기록 보존, AWS 데이터와 복제 정상화, WAS 검증을 마친 뒤 DNS를 복구합니다.

## 모니터링

| 확인할 상황 | 신호와 확인 경로 |
|---|---|
| 웹 오류, API 지연, RDS 부하, VPN 단절 | [CloudWatch 경보](infra/envs/aws-prod/monitoring/core-alarms.tf)와 [성능 지표](infra/envs/aws-prod/monitoring/performance.tf)를 리전별 SNS → Amazon Q → Slack으로 전달합니다. Grafana EC2가 멈춰도 이 경로는 별도로 동작합니다. |
| RDS 전환 시작·완료, Grafana EC2 중지 | [EventBridge](infra/envs/aws-prod/monitoring/events.tf)가 해당 이벤트를 서울 SNS로 보냅니다. [Slack 채널 연결](infra/envs/aws-prod/monitoring/slack.tf)은 서울과 버지니아 두 주제를 구독합니다. |
| 화면은 열리지만 목록 조회 실패 | [저장소의 외부 검사 설정](infra/envs/aws-prod/existing-prod.auto.tfvars)은 `/petclinic/`의 HTML 문구만 확인합니다. 진료 API 응답과 WAS·Proxy 상태도 확인합니다. DR 전환 중의 API 검사는 별도입니다. |
| EKS·DB 로그 또는 감사 기록 조사 | [CloudWatch Logs와 S3 보관](infra/envs/aws-prod/S3/) 및 [관제 EC2의 Prometheus·Loki](infra/observability-ec2/docker/)를 확인합니다. [CloudTrail의 S3 데이터 이벤트](infra/envs/aws-prod/S3/audit.tf)는 쓰기만 수집하므로 이 설정으로는 state 다운로드를 추적할 수 없습니다. |
| Azure에서 웹 오류나 복제 단절 조사 | Log Analytics의 `AGWAccessLogs`에서 웹 요청, `AzureDiagnostics`에서 VPN, `PGSQLServerLogs`에서 DB 오류를 확인합니다. [게이트웨이 진단 설정](infra/envs/azure-dr/gateway-diagnostics.tf) · [DB 진단 설정](infra/envs/azure-dr/auzre-db-logs/diagnostics.tf) |

## Terraform 실행 위치

`tfstate`는 코드와 실제 자원을 연결한 관리 기록입니다. 폴더마다 관리하는 자원이 다르므로 **한 폴더에서 나온 `No changes`는 그 폴더에만 해당합니다.** 예를 들어 Azure VM에서 서울 RDS로 접속할 때 허용할 출발지는 [AWS 보안그룹](infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn-sg.tf)에서 정합니다. 이 규칙의 변경은 `aws-prod`에서 확인합니다.

| 저장소 루트 기준 폴더 | 담당 범위 | 원격 state 위치 |
|---|---|---|
| [infra/bootstrap/aws](infra/bootstrap/aws/README.md) | AWS state 버킷, GitHub OIDC, 팀원용 plan 역할 | S3 · `petclinic/bootstrap/terraform.tfstate` (기존 환경의 backend override 사용) |
| [infra/envs/aws-prod](infra/envs/aws-prod/README.md) | 서울 VPC, EKS, DB, 글로벌 웹 진입점, 경보, 버지니아 DR 실행 자원 | S3 · `petclinic/aws-prod/terraform.tfstate` |
| [infra/envs/argocd](infra/envs/argocd/README.md) | 기존 EKS의 Argo CD Helm 릴리스. 사설 EKS API 접근 필요 | S3 · `petclinic/argocd/terraform.tfstate` |
| [infra/envs/grafana-alerts](infra/envs/grafana-alerts/README.md) | Grafana API로 선택한 경보와 Slack 수신처 관리. 기본 활성 규칙은 0개 | S3 · `petclinic/grafana-alerts/terraform.tfstate` (버킷·리전 별도 지정) |
| [infra/envs/azure-dr](infra/envs/azure-dr/README.md) | VNet, VPN, VM, PostgreSQL, 게이트웨이 주변 네트워크, 진단 설정 | Azure Blob · `tfstate` 컨테이너의 `petclinic/azure-dr/terraform.tfstate` |

## 운영 plan

저장소 루트에서 `terraform version`으로 **1.12.2**를 확인합니다. [GitHub Actions](.github/workflows/terraform-check.yml)는 코드 형식과 구성, TFLint, Checkov를 검사합니다. 원격 state를 연결하지 않으며 Checkov는 발견 사항을 보고하는 방식입니다. 실제 생성·변경·삭제 수는 아래 명령으로 확인합니다.

`tfvars`는 이번 실행에 넣을 설정입니다. 기존 로컬 입력이 섞이지 않도록 깨끗한 체크아웃에서 실행합니다. 아래 Bash 명령은 최신 파일을 임시 디렉터리에 받고 종료 시 지웁니다. state는 `init`으로 연결한 backend를 통해 읽습니다. 입력 파일·state·저장한 plan에는 민감한 값이 포함될 수 있으므로 Git에 올리지 않습니다.

### AWS PROD

1. [개인 로그인과 역할 프로필](infra/bootstrap/aws/README.md)을 준비합니다. `aws sts get-caller-identity --profile petclinic-prod-plan` 결과에서 PROD 계정과 `assumed-role/petclinic-team-terraform-plan/`을 확인합니다.
2. 아래 명령으로 DR Lambda 두 개를 로컬에서 빌드하고 전체 plan을 확인합니다. 빌드가 빠지면 Terraform의 ZIP·소스 일치 검사에서 중단될 수 있습니다.

```bash
(
  set -eu
  umask 077
  export AWS_PROFILE=petclinic-prod-plan
  tmp_dir=$(mktemp -d /tmp/petclinic-plan.XXXXXXXX)
  trap 'rm -f "$tmp_dir/prod.tfvars.json" && rmdir "$tmp_dir"' EXIT
  aws s3 cp s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json "$tmp_dir/prod.tfvars.json"
  python3 infra/envs/aws-prod/dr-failover/db/tools/build.py
  python3 infra/envs/aws-prod/dr-failover/azure-preparation/tools/build_activation_entry.py
  terraform -chdir=infra/envs/aws-prod init -input=false -lockfile=readonly
  terraform -chdir=infra/envs/aws-prod plan -input=false -lock-timeout=2m -var-file="$tmp_dir/prod.tfvars.json"
)
```

- 입력에서 `azure_tenant_id`, `azure_client_id`를 확인합니다. [노드 그룹](infra/envs/aws-prod/eks/nodes.tf)은 `app-m7i-al2023` 하나이며 `m7i.large`를 사용합니다. [입력 선언](infra/envs/aws-prod/variables.tf)에 `ubuntu_eks_ami_id`가 아직 필수로 남아 있어도 Ubuntu 노드를 만들지는 않습니다.
- [시작 Lambda](infra/envs/aws-prod/dr-failover/azure-preparation/main.tf)와 [DB Lambda](infra/envs/aws-prod/dr-failover/db/main.tf)는 현재 `source_code_hash` 변경을 무시합니다. ZIP을 다시 빌드한 후에도 기존 함수에 새 코드가 배포됐는지는 별도로 확인합니다.

### Azure DR

`az login` 후 `az account show`에서 `FINAL`이 있는 구독인지 확인합니다. [Blob 접근 권한과 입력 준비](infra/envs/azure-dr/README.md)를 마친 후 실행합니다.

```bash
(
  set -eu
  umask 077
  tmp_dir=$(mktemp -d /tmp/petclinic-plan.XXXXXXXX)
  trap 'rm -f "$tmp_dir/dr.tfvars.json" && rmdir "$tmp_dir"' EXIT
  az storage blob download --auth-mode login --account-name stpetclinicdrtfstate \
    --container-name tfstate --name petclinic/azure-dr/terraform.tfvars.json \
    --file "$tmp_dir/dr.tfvars.json" --output none
  terraform -chdir=infra/envs/azure-dr init -input=false -lockfile=readonly
  terraform -chdir=infra/envs/azure-dr plan -input=false -lock-timeout=2m -var-file="$tmp_dir/dr.tfvars.json"
)
```

- `vm_ssh_extra_ip`와 `grafana_viewer_ip`는 필수 입력입니다. 추가 IP를 허용하지 않을 때만 빈 문자열로 정합니다. `grafana_public_until`을 사용했다면 종료 후 새 plan과 apply로 임시 규칙 제거를 확인합니다.
- Application Gateway 본체가 없는 기간에는 `log_application_gateway_name`을 `null`로 지정해야 [기존 게이트웨이 조회](infra/envs/azure-dr/gateway-diagnostics.tf)를 건너뜁니다. 다시 연결할 때는 실제 이름과 기존 진단 설정의 state 등록 여부를 확인합니다.

두 예시는 plan에서 끝납니다. 배포 담당자는 적용 직전 같은 코드와 입력으로 변경 목록을 검토하고, 예상하지 않은 삭제·교체가 있으면 원인을 먼저 확인합니다.

## 재구축

1. **기반 준비** — [기존 state와 새 환경을 구분](infra/STATE.md)하고 계정·구독, 도메인 위임, 백업, 비밀값을 확인합니다. 새 환경에서는 PROD 자동 입력 파일과 DR 코드에 지정된 리소스 이름·구독을 먼저 검토합니다.
2. **서비스 준비** — EKS와 DB를 만든 후 Secret 값과 Proxy 연결을 확인합니다. [SSM 항목](docs/kubernetes-ssm.md)을 동기화하고 Kubernetes 컨트롤러가 내부 ALB를 만들면 [CloudFront 원본](infra/envs/aws-prod/cloudfront/data.tf)을 연결합니다.
3. **웹 배포** — `terraform -chdir=infra/envs/aws-prod output -json web_deploy` 결과를 웹 배포 담당자에게 전달합니다. S3 업로드와 캐시 갱신 후 화면과 진료 API를 각각 확인합니다.
4. **복구 검증** — VPN, 복제 구독, 양쪽 데이터, 알림 수신을 확인합니다. 데이터 복원에는 DB 백업이 필요합니다. [RDS 삭제 보호](infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf)와 [Proxy](infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf)·[일부 Secret](infra/envs/aws-prod/seoul-vpc1-service/rds-credential-secrets.tf)의 삭제 방지가 있어 전체 `destroy` 후 `apply` 두 명령만으로 재구축할 수 없습니다.
