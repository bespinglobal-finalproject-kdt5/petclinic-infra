# Azure 재해복구 환경

`infra/envs/azure-dr/`는 Korea Central DR Terraform 루트다. 기존 리소스 그룹 `FINAL`을 data로 읽고 VNet·사설 Flexible Server·DR 서비스 VM·Grafana VM을 관리한다. AWS는 별도 [AWS 운영 환경](../aws-prod/README.md) 루트와 state를 사용한다.

2026-12-09 Azure API 조회에서 `Pet-DR-appgw` Application Gateway가 실제 운영 중임을 확인했다. **게이트웨이 본체는 이 Terraform state 밖에 있고**, 그 게이트웨이가 사용하는 서브넷·보안그룹·공인 IP·서브넷과 보안그룹 연결은 기존 state에 있다. 이 네 자원의 선언을 [appgw-network.tf](appgw-network.tf)에 추가해 일반 apply가 삭제 대상으로 판단하지 않게 했다. 본체를 import하거나 새로 만드는 작업은 포함하지 않는다. [운영 토폴로지](../../../docs/architecture/production-topology.md)는 코드와 실제 운영 범위를 함께 확인해서 읽는다.

구독 ID, 노트북 IP, SSH 공개키, DB 비밀번호는 `terraform.tfvars`에만 둔다. 예시는 [terraform.tfvars.example](terraform.tfvars.example)다. `*.tfvars`는 Git에 올리지 않는다.

| 항목 | 현재 기준 |
|---|---|
| VNet | `Services-VNet` `10.30.0.0/24`. `GatewaySubnet` `10.30.0.96/27` 위에 `Pet-DR-vpngw`(VpnGw1AZ, 라우트 기반). 복제 구독 host는 아직 NLB다 |
| 프라이빗 | `Pet-DR-private-1` `10.30.0.0/27`, Ubuntu 24.04 서비스 VM. 현재 크기는 `Standard_D4s_v5`, 사설 IP는 고정 `10.30.0.4`, 시스템 할당 관리 ID 사용. SSH 22는 `my_ip`만 허용 |
| 웹 진입 경로 | `Pet-DR-public-1` `10.30.0.64/27`의 기존 Application Gateway가 서비스 VM `10.30.0.4:80`으로 연결. 서비스 VM 보안그룹은 이 서브넷에서 오는 80번 요청을 허용 |
| DB | `Pet-DR-db-1` `10.30.0.32/27` 위임, PostgreSQL 16 Flexible Server, `Standard_B2ats_v2`(2 vCore, 1 GiB), 공인 접속 꺼짐 |
| NAT | VM·DB 서브넷이 인터넷으로 송신할 때 `Public-IP`를 쓴다. 서울 사설 RDS로의 접근에는 두 클라우드 사이의 라우팅이 별도로 필요하다. |
| 접속 | 노트북 → VM 공인 IP SSH → VM에서 사설 FQDN으로 `psql` |
| 자격 증명과 state | Azure CLI로 로그인한 운영자가 Entra ID로 전용 Blob 컨테이너에 접근한다. DB 관리자 비밀번호가 포함되는 state는 팀 배포 권한으로 보호한다. |
| 환경 태그 | DR 환경의 `environment` 값은 `azure_dr` |
| 후속 | 컨테이너, Route 53 80/443 |

### 현재 운영 구성을 코드에 반영한 이유

포털과 Azure API는 지금 존재하는 자원 상태를 보여 주고, Terraform 코드는 다음 apply에서 맞추려는 설정이다. 콘솔에서 변경해도 Git이 자동으로 갱신되지는 않는다. 이번에는 운영 구성을 유지하라는 요청에 따라 실제 상태를 코드에 반영했다. 포털에 보이는 모든 설정이 항상 올바르다는 의미는 아니다.

| 대상 | 변경 전 plan에서 하려던 일 | 수정 후 |
|---|---|---|
| Application Gateway 주변 자원 | state에는 있지만 코드에 없는 네 자원을 삭제 | 기존 Terraform 주소 그대로 선언해 유지. state 이동·import 불필요 |
| 서비스 VM 크기 | `Standard_D4s_v5`에서 `Standard_B2s`로 축소 | `vm_size` 기본값을 실제 크기로 설정. 다른 환경은 tfvars로 지정 가능 |
| 서비스 VM 관리 ID | 기존 시스템 할당 관리 ID 제거 | `identity { type = "SystemAssigned" }`를 선언해 유지 |
| 서비스 VM 사설 IP | 고정 할당에서 동적으로 변경 | `vm_private_ip` 기본값 `10.30.0.4`로 고정. 기존 게이트웨이 백엔드 주소 유지 |
| 서비스 VM의 80번 허용 규칙 | 기존 게이트웨이의 웹 요청 허용을 제거 | 출발지를 게이트웨이 서브넷 출력값으로 연결해 유지 |
| Grafana VM과 권한 | 첫 부팅 설정 차이로 VM과 역할 할당 2개 교체 | `custom_data`만 `ignore_changes`로 지정. 다른 VM 속성은 계속 비교 |

서비스 VM의 새 변수 두 개는 현재 운영값을 기본값으로 사용하므로, 기존 공유 `terraform.tfvars.json`은 수정하지 않아도 된다. 다른 환경에서 `vm_private_ip`를 바꿀 때는 실제 Application Gateway 백엔드 주소도 함께 맞춰야 한다. 본체가 이 코드 밖에 있어 자동으로 변경되지 않는다.

Grafana의 교체 원인은 기존 state의 첫 부팅 스크립트와 현재 코드 사이의 Windows/Linux 줄바꿈 차이, 데이터소스 내용 차이였다. state의 초기 설정에는 현재 템플릿에 없는 Prometheus·Loki 데이터소스 내용도 있었다. 이것은 최초 설치 입력값의 비교이며 **현재 VM 디스크에 저장된 설정까지 조사한 결과는 아니다.**

`ignore_changes = [custom_data]`는 기존 VM을 보존하기 위한 제한적인 선택이다. **이후 설치 스크립트를 수정해도 기존 VM에는 자동 반영되지 않는다.** 기존 Grafana 설정 변경은 담당자가 별도 배포 절차로 진행해야 한다. VM을 새로 생성할 때는 저장소의 현재 스크립트를 사용하므로, 이번 PR만으로 기존 VM 내부 설정·대시보드까지 완전히 재구축할 수 있다고 보장하지 않는다. `ignore_changes = all`이나 `prevent_destroy`는 추가하지 않았다.

### 실제 Azure plan 검증 결과

2026-12-09, Terraform 1.12.2 / AzureRM 5.15.0, `ba005` 개인 Azure 로그인, 구독 `b560586a-65a7-4ad6-9301-a7ae749b0155`로 확인했다. 기존 Blob state와 같은 Blob에서 다운로드한 공유 tfvars를 사용했다.

- 수정 전 main `38c427f`: 추가 3개·변경 3개·삭제 7개. 추가·삭제에는 Grafana VM과 역할 할당 2개의 교체가 포함된다.
- 수정 후: **추가 0개·변경 0개·삭제 0개**, `plan -detailed-exitcode` 종료 코드 0.
- `terraform fmt -check -recursive infra`, Azure `terraform validate` 통과.
- `apply`, `destroy`, state import·이동·직접 편집은 실행하지 않았다. Azure provider 자동 등록을 끈 환경(`ARM_RESOURCE_PROVIDER_REGISTRATIONS=none`)에서 plan만 수행했다.

이는 확인 시점과 해당 입력값 기준의 결과다. 운영 자원이나 코드가 바뀌면 apply 전에 다시 plan을 확인한다. Application Gateway 본체와 VM 내부의 실제 서비스 동작은 이 plan 결과만으로 검증되지 않는다.

### PR에서 검증하는 항목

GitHub Actions는 `fmt`, `init -backend=false -lockfile=readonly`, `validate`, TFLint와 Checkov를 실행한다. CI에는 Azure 자격 증명이 필요 없다. 실제 Azure 변경 목록은 담당자가 아래 plan으로 확인한다.

### 팀원이 Azure 환경에 연결하는 방법

1. `az login` 후 `az account set --subscription <구독-ID>`로 `FINAL`이 있는 구독을 선택한다. 로컬 입력은 [예시 파일](terraform.tfvars.example)을 참고한다.
2. 운영자의 Entra 보안 그룹에 `tfstate` 컨테이너 범위로 `Storage Blob Data Contributor`를 부여한다. VM·DB를 만들 리소스 그룹 권한은 별도로 관리한다.
3. 처음 체크아웃했다면 저장소 루트에서 아래 명령을 실행한다. 첫 배포 전 검토 대상은 Azure DR 리소스다. 이미 로컬에서 배포한 이력이 있다면 먼저 [기존 state 이전 절차](../../STATE.md)를 확인한다.

```bash
terraform -chdir=infra/envs/azure-dr init -lockfile=readonly
terraform -chdir=infra/envs/azure-dr plan
```

[CI 정의](../../../.github/workflows/terraform-check.yml) · [서울 RDS 정의](../aws-prod/seoul-vpc1-service/rds-database.tf) · [대역 예약 근거](../../NETWORK.md) · [환경별 state](../../STATE.md) · [공통 태그](../../TAGS.md)
