# PetClinic 토폴로지 읽는 법

[README](../../README.md) · [PNG 확대](current-topology.drawio.png) · [draw.io 원본](current-topology.drawio)

![평상시 AWS 서비스, 복구 시 Azure 서비스, DR 제어와 Slack 알림 경로](current-topology.drawio.png)

2026-12-15에 [인프라 #188](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/commit/dc907831a3150e50b79c77d83822c54a65761709), [Kubernetes](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/tree/c365e50418400a972ae71f7a078d0ebfbd95125f), [애플리케이션](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app/tree/021186ed7b3e3ca5588621f03e3ba95efe07c7cd) 기준으로 정리했습니다. 실선은 조회·요청·실행 순서, 점선은 평상시 데이터가 복제되는 방향입니다. 두 줄의 Route 53은 같은 도메인의 전환 전후를 보여 줍니다.

## 01 · AWS에서 화면과 데이터가 만나는 과정

1. 브라우저가 [Route 53의 A·AAAA 별칭](../../infra/envs/aws-prod/cloudfront/dns.tf)을 조회한 뒤 CloudFront에 HTTPS로 접속합니다. [WAF](../../infra/envs/aws-prod/cloudfront/waf.tf)는 요청을 검사하고 세 규칙 그룹의 일치 건수를 집계합니다.
2. [SPA 모드](../../infra/envs/aws-prod/cloudfront/cloudfront.tf)에서는 `/`와 `/petclinic`을 `/petclinic/`으로 보냅니다. 확장자가 없는 화면 경로는 `index.html`로 바꿉니다. OAC는 CloudFront가 비공개 S3에 서명한 요청을 보내도록 하는 설정입니다.
3. `/petclinic/api`와 하위 경로는 [VPC Origin](../../infra/envs/aws-prod/cloudfront/vpc-origin.tf)을 통해 내부 ALB로 전달됩니다. [HTTPRoute](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/networking/internal/gateway.yaml)는 `was-blue:9966`에 가중치 100을 지정합니다. 배포 색상이 바뀌면 [경보 대상 태그](../../infra/envs/aws-prod/existing-prod.auto.tfvars)도 맞춥니다.
4. [EKS의 서비스 계정](../../infra/envs/aws-prod/eks/was-proxy-iam.tf) `was-proxy-iam`이 맡은 IAM 역할로 WAS가 [RDS Proxy](../../infra/envs/aws-prod/seoul-vpc1-service/rds-proxy.tf)에 접속합니다. Proxy는 앱 전용 Secret을 읽어 PostgreSQL에 로그인합니다. [EKS에서 RDS로 직접 접근할 수 있는 보안그룹 규칙](../../infra/envs/aws-prod/connectivity/security-groups.tf)도 남아 있으므로 앱의 접속 경로와 네트워크 허용 범위를 구분합니다.

## 02 · 네트워크와 복제

| 영역 | 주소와 자원 | 연결 목적 |
|---|---|---|
| [서울 서비스 VPC](../../infra/envs/aws-prod/seoul-vpc1-service/subnets.tf) | `10.10.0.0/22` · 두 AZ에 앱, DB, 퍼블릭 서브넷을 각각 하나씩 배치 | [EKS 노드 그룹](../../infra/envs/aws-prod/eks/nodes.tf) `app-m7i-al2023`과 [Multi-AZ RDS](../../infra/envs/aws-prod/seoul-vpc1-service/rds-database.tf)를 분리합니다. |
| [서울 관리 VPC](../../infra/envs/aws-prod/seoul-vpc2-management/main.tf) | `10.20.0.0/24` · 빌드·관리·Grafana EC2 | [피어링](../../infra/envs/aws-prod/connectivity/)을 통해 관리 EC2가 사설 EKS API와 DB에 접속합니다. 사용자 요청은 관리 EC2를 거치지 않습니다. |
| [Azure VNet](../../infra/envs/azure-dr/network.tf) | `10.30.0.0/24` · 서비스 VM `.0/27`, DB `.32/27`, App Gateway `.64/27`, VPN Gateway `.96/27` | 전환 후 Application Gateway가 `10.30.0.4:80`으로 전달합니다. VM의 WAS는 [사설 Flexible Server](../../infra/envs/azure-dr/database.tf)를 사용합니다. |

**평상시 복제**에서 Azure DB 구독이 [DB 전용 경로](../../infra/envs/azure-dr/db-route.tf)와 [VPN 1번 터널](../../infra/envs/azure-dr/vpn.tf)을 통해 서울 RDS에 접속합니다. AWS에는 [Azure VNet으로 돌아가는 경로](../../infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn.tf)가 필요합니다. [RDS 수신 규칙](../../infra/envs/aws-prod/seoul-vpc1-service/azure-dr-vpn-sg.tf)은 복제용 DB 서브넷과 SQL 확인용 서비스 VM 한 대를 구분합니다. 서비스 VM이 접속할 수 있다는 사실만으로 구독의 동작을 확인할 수는 없습니다.

**게이트웨이 관리 범위**는 세 부분으로 나뉩니다. Terraform은 [서브넷·고정 공인 IP·보안그룹과 연결](../../infra/envs/azure-dr/appgw-network.tf)을 관리합니다. 본체는 Azure Terraform의 생성 대상에서 제외되며 [통합 전환 절차](../../infra/envs/aws-prod/dr-failover/azure-preparation/main.tf)의 `EnsureGateway`가 준비 상태를 확인합니다. [로그 설정](../../infra/envs/azure-dr/gateway-diagnostics.tf)은 이름으로 본체를 조회하므로 복귀 후 본체가 없어지면 입력도 함께 확인합니다.

## 03 · 복구를 지휘하는 경로

미국 동부의 시작 Lambda가 DNS를 백업하고 Step Functions 실행을 시작합니다. 운영자는 **같은 실행 ARN**으로 VM, Gateway, 업무 계정 차단, 데이터 비교, 앱 기동, DNS 전환 결과를 단계별로 확인·승인합니다. DB 작업은 내부 Lambda가 처리합니다. [통합 시작 절차](../../infra/envs/aws-prod/dr-failover/azure-preparation/ROUTE53-BACKUP.md) · [DB 검증](../../infra/envs/aws-prod/dr-failover/db/README.md)

Azure 백엔드와 HTTPS·readiness·조회 API가 정상이어야 DNS 변경안을 만들 수 있습니다. [DNS 전환 승인](../../infra/envs/aws-prod/dr-failover/traffic-switch/README.md) 후에는 Azure A 레코드와 기존 AWS AAAA 제거 여부를 확인합니다. 애플리케이션 쓰기 시험이나 자동 원복은 이 절차에 포함되지 않습니다. Azure에서 새로 입력한 기록을 보존한 뒤 [복귀 런북](../runbooks/dr-failback.md)을 따릅니다.

## 04 · 장애를 알리는 경로

AWS 지표는 [CloudWatch 경보](../../infra/envs/aws-prod/monitoring/outer-alarms.tf), RDS 전환과 Grafana EC2 정지는 [EventBridge 이벤트](../../infra/envs/aws-prod/monitoring/events.tf)로 감지합니다. [Amazon Q](../../infra/envs/aws-prod/monitoring/slack.tf)가 서울과 버지니아의 SNS 주제를 구독해 Slack으로 전달합니다. 서울 전체의 장애 시 서울 경보가 전달되지 않을 수 있습니다. 버지니아의 웹 검사가 성공해도 DB 조회 성공 여부는 별도로 확인합니다.

[Grafana 자체 경보](../../infra/envs/grafana-alerts/main.tf)는 별도 실행 폴더에서 선택합니다. Azure DB·Application Gateway·VPN 진단 로그는 Log Analytics로 보냅니다. 로그가 들어오는지, Grafana 패널이 표시되는지, Slack으로 알림이 가는지는 각각 확인해야 합니다.
