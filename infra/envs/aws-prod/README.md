# AWS 운영 환경

[현재 토폴로지](../../../docs/architecture/current-topology.md) · [AWS 운영 plan과 DR ZIP 빌드](../../../README.md#aws-prod) · [재구축](../../../README.md#재구축)

`infra/envs/aws-prod/`는 서울 리소스 및 글로벌 서비스를 함께 관리하는 Terraform 루트다. 운영 state는 서울 S3 버킷 `petclinic-prod-tfstate-seoul`의 `petclinic/aws-prod/terraform.tfstate`에 저장하며 S3 잠금 파일을 사용한다. [루트 모듈 연결](main.tf) · [backend 설정](backend.tf) · [state 접근과 복구](../../STATE.md)

## 모듈 구성

기존 DNS 영역과 WAF가 state에 없을 때만 [명시적인 ID로 가져온다](imports.tf). 공개 배포에서는 [내부 ALB 태그와 VPC](cloudfront/data.tf)를 확인한다.

| 하위 모듈 | 관리하는 자원 |
|---|---|
| [seoul_vpc1](seoul-vpc1-service/main.tf) | 서울 서비스 VPC, 앱·DB·퍼블릭 서브넷 각 2개, IGW·NAT, 피어링 반환 경로, [Azure DR VPN과 RDS 5432 규칙](seoul-vpc1-service/azure-dr-vpn-sg.tf), [Multi-AZ RDS PostgreSQL](seoul-vpc1-service/rds-database.tf) |
| [seoul_vpc2](seoul-vpc2-management/main.tf) | 서울 관리 VPC와 두 서브넷, 관리 IGW·NAT, 빌드·관리·Grafana EC2, SSM 엔드포인트. [EC2 모듈 연결](seoul-vpc2-management/servers.tf) |
| [connectivity](connectivity/) | 서울 VPC 간 피어링과 양방향 DNS 해석 옵션, 관리 EC2·EKS·RDS 간 보안 그룹 규칙 |
| [eks](eks/cluster.tf) | 비공개 EKS 클러스터, 관리형 노드 그룹, EKS 애드온, 관리자 접근 권한, 컨트롤러 IAM 역할 |
| [cloudfront](cloudfront/cloudfront.tf) | Route 53, CloudFront용 미국 동부 ACM 인증서, ALB용 서울 ACM 인증서, CloudFront 배포 및 선택적 VPC Origin, 비공개 S3, WAF |
| [monitoring](monitoring/slack.tf) | 서울·버지니아 SNS, CloudWatch 경보, EventBridge와 Amazon Q의 Slack 연동 |
| [audit](S3/), [rds_cloud_log](RDS-cloud-log/) | CloudTrail, 접근·DB·EKS 로그 수집과 보관 |
| [dr_activation 및 db_dr_failover](dr-failover/README.md) | 버지니아에서 실행할 DR Lambda와 Step Functions. 실행·승인은 별도 |

기존 서울 운영 state를 사용하는 배포 담당자는 모듈 분리 전 주소가 남아 있는지 확인한다. 아래 state 관리 문서의 주소표로 이전한 뒤 전체 plan에서 AWS 리소스 생성·변경·삭제가 각각 0건인지 확인한다. [서울 운영 state 주소 이전](../../STATE.md#서울-모듈-주소-이전)

`connectivity` 모듈은 관리 EC2에서 피어링을 거쳐 EKS API(TCP 443)와 RDS(TCP 5432)로 가는 규칙을 연결한다. 같은 서비스 VPC 안에서 RDS로 접속하는 EKS 워크로드에는 EKS 클러스터 보안 그룹을 출발지로 허용한다. [모듈 간 보안 그룹 규칙](connectivity/security-groups.tf) · [관리 역할의 EKS 권한](management-access.tf) · [서브넷별 경로](SUBNET-RULES.md)

## 운영 입력과 출력

기존 PROD는 [공유 tfvars 다운로드와 plan 절차](../../../README.md#aws-prod)를 따른다. 아래는 주요 입력이다. [전체 선언](variables.tf)과 [자동 입력](existing-prod.auto.tfvars)을 함께 확인한다.

| 입력 | 값 |
|---|---|
| `aws_account_id` | 승인된 운영 AWS 계정의 12자리 ID |
| `aws_region` | `ap-northeast-2` |
| `availability_zones` | 서로 다른 서울 표준 AZ 2개. 운영 순서는 2a, 2c이며 관리 VPC의 두 서브넷은 첫 번째 AZ를 사용한다. |
| `node_release_version`, `addon_versions` | 필수 입력. 서울에서 사용할 노드 AMI 릴리스와 `vpc-cni`, `coredns`, `kube-proxy`, `metrics-server`의 빌드 버전을 지정한다. |
| `cluster_name`, `kubernetes_version`, `node_instance_type`, `node_scaling` | 기본 클러스터는 `petclinic-prod-eks`, Kubernetes 1.36이다. [현재 노드 그룹](eks/nodes.tf)은 `app-m7i-al2023` 하나이며 `m7i.large`를 직접 지정한다. `node_instance_type`은 이 그룹의 사양을 바꾸지 않는다. 기본 최소 2·희망 2·최대 4대이고 운영 중 희망 수는 Cluster Autoscaler가 조정한다. |
| `ubuntu_eks_ami_id` | 입력은 여전히 필수지만 현재 노드 그룹은 AL2023 릴리스를 사용한다. |
| `azure_tenant_id`, `azure_client_id` | 통합 DR 실행용 Entra 앱의 테넌트·클라이언트 ID다. |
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

[평상시 A·AAAA](cloudfront/dns.tf)는 CloudFront를 가리킨다. [배포 설정](cloudfront/cloudfront.tf)에서 `serve_spa_from_s3 = true`이면 화면과 정적 파일은 S3로, `/petclinic/api`와 하위 경로는 내부 ALB로 보낸다. `serve_static_from_s3`만 켜면 일부 파일만 S3로 가고 HTML은 ALB로 간다. API만 전달하는 현재 HTTPRoute에서는 HTML을 제공할 별도 경로 없이 SPA 모드를 끄면 화면이 열리지 않을 수 있다.

웹 배포 담당자는 [출력](outputs.tf) `web_deploy`를 GitHub의 `s3-deploy` 환경 변수 `WEB_DEPLOY_TARGET`과 대조한다. EKS의 WAS는 [SSM의 Proxy 설정](../../../docs/kubernetes-ssm.md)을 사용한다.

## Azure DR에서 RDS로 가는 경로

Azure DB 구독은 `10.30.0.32/27`에서 VPN을 통해 RDS writer의 사설 주소에 접속한다. [보안그룹](seoul-vpc1-service/azure-dr-vpn-sg.tf)은 SQL 확인용 서비스 VM `10.30.0.4/32`에도 별도로 TCP 5432를 허용한다. [DB 반환 경로](seoul-vpc1-service/main.tf)는 VPN을 사용하는 경우 `10.30.0.0/24`를 가상 프라이빗 게이트웨이로 보낸다.

[DR 전환](dr-failover/README.md) 후에는 일반 plan이 CloudFront로 DNS를 되돌리려 할 수 있다. [복귀 절차](../../../docs/runbooks/dr-failback.md)에 따라 데이터와 서비스 준비를 확인한다.

## 서울 빌드·관리 서버

퍼블릭 빌드 EC2에는 EIP를 연결한다. 프라이빗 관리 EC2는 SSM 엔드포인트로 운영 세션을 열고, 서비스 VPC 피어링으로 EKS API와 PostgreSQL에 접근한다. [서버별 사양·보안 그룹·SSM 접속 명령](seoul-vpc2-management/README.md)

## 검증과 배포

PR을 열면 Terraform 1.12.2로 `fmt`, `init -backend=false`, `validate`를 실행하고 TFLint와 Checkov로 검사한다. 배포 담당자는 승인된 AWS 프로필로 S3 backend를 초기화하고, 운영 plan에서 생성·변경·삭제 대상을 확인한 후 저장한 plan을 적용한다. [CI 정의](../../../.github/workflows/terraform-check.yml) · [운영 backend 연결 절차](../../STATE.md)

EKS 모듈 분리 이전 체크아웃을 갱신했다면 운영 루트에서 `terraform init`을 실행해 새 모듈 경로를 읽는다. `terraform state list module.eks`로 서울 운영 state에 기록된 EKS 주소를 확인할 수 있다. [운영 backend](backend.tf) · [이전 버전의 state 복구](../../STATE.md)

CloudFront 원본을 연결할 때는 서울 서비스 서브넷의 여유 IP, VPC Origin 할당량과 서비스 연결 역할 권한을 확인한다. DNS에는 이미 위임된 운영 영역을 사용한다. [도메인 import](imports.tf) · [ALB 인수 절차](SUBNET-RULES.md)

빌드 서버 추가와 피어링 복원 이전 배치도는 참고용으로 보존한다. 현재 라우팅은 서브넷 문서를 기준으로 확인한다. [이전 전체 배치도](../../../docs/architecture/awsdac/overview.png) · [이전 서울 서비스망](../../../docs/architecture/awsdac/seoul-network.png) · [현재 서브넷과 라우팅](SUBNET-RULES.md)

### 새 계정 준비와 내부 ALB 교체

계정의 state 버킷과 팀원용 plan 역할을 먼저 준비한다. [AWS 계정 초기 설정](../../bootstrap/aws/README.md)

EKS 컨트롤러가 내부 ALB를 재생성하면 ARN도 바뀐다. 공개 모드에서 Terraform은 클러스터 이름과 `petclinic/petclinic-internal` Gateway 태그로 ALB를 다시 찾고 내부용·서울 서비스 VPC인지 검증한다. 이 조회는 plan/apply 시 실행된다. CloudFront에서 기존 VPC origin이 이미 연결돼 있다면 연결 해제와 새 origin 배포 순서가 필요하다. 재배포 후에는 운영 도메인에서 웹 화면을 열고 보호자 조회 요청이 새 ALB를 거쳐 EKS의 WAS까지 도달하는지 확인한다. [PROD 재구축 안내](../../../docs/고객사-PROD-재구축.md)

### DNS·WAF 신규 생성과 기존 자원 인수

PROD state가 이미 관리하는 DNS·WAF는 입력 없이 기존 주소를 유지한다. 빈 환경에서도 두 import 입력을 비우면 새로 생성한다. 같은 도메인의 영역이 이미 위임돼 있고 현재 state에 없다면 기존 영역 ID를 `existing_zone_id`로 전달한다. 기존 WAF도 인수가 필요할 때만 `existing_waf_import_id`를 지정한다. 인수 완료 후 이 두 입력을 제거한다. 새 영역은 등록처 또는 상위 DNS에서 새 네임서버에 위임해야 인증서 검증이 완료된다.
