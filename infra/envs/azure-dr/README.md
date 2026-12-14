# Azure 재해복구 환경

`infra/envs/azure-dr/`는 Korea Central DR Terraform 루트다. 기존 리소스 그룹 `FINAL`을 data로 읽고 VNet·사설 Flexible Server·DR 서비스 VM·Grafana VM을 관리한다. AWS는 별도 [AWS 운영 환경](../aws-prod/README.md) 루트와 state를 사용한다.

2026-12-09 기준 **`Pet-DR-appgw` Application Gateway 본체·리스너·백엔드·헬스체크 프로브·라우팅은 Azure 콘솔에서 관리한다.** 전용 서브넷·공인 IP·보안그룹·서브넷과 보안그룹 연결은 [appgw-network.tf](appgw-network.tf)에서 Terraform으로 관리한다. 잠시 state에서 제외했던 네 자원은 기존 Azure ID로 다시 import했다. 본체는 import하거나 코드에 추가하지 않았다. [운영 토폴로지](../../../docs/architecture/production-topology.md)는 코드와 실제 운영 범위를 함께 확인해서 읽는다.

구독 ID, 노트북 IP, SSH 공개키, DB 비밀번호는 `terraform.tfvars`에만 둔다. 예시는 [terraform.tfvars.example](terraform.tfvars.example)다. `*.tfvars`는 Git에 올리지 않는다.

| 항목 | 현재 기준 |
|---|---|
| VNet | `Services-VNet` `10.30.0.0/24`. `GatewaySubnet` `10.30.0.96/27` 위에 `Pet-DR-vpngw`(VpnGw1AZ, 라우트 기반). 복제 구독 host는 아직 NLB다 |
| 프라이빗 | `Pet-DR-private-1` `10.30.0.0/27`, Ubuntu 24.04 서비스 VM. 현재 크기는 `Standard_D4s_v5`, 사설 IP는 고정 `10.30.0.4`, 시스템 할당 관리 ID 사용. SSH 22는 `my_ip`와 별도 승인한 `vm_ssh_extra_ip`만 허용 |
| 웹 진입 경로 | `Pet-DR-public-1` `10.30.0.64/27`의 기존 Application Gateway가 서비스 VM `10.30.0.4:80`으로 연결. 서비스 VM 보안그룹은 이 서브넷에서 오는 80번 요청을 허용 |
| DB | `Pet-DR-db-1` `10.30.0.32/27` 위임, PostgreSQL 16 Flexible Server, `Standard_B2ats_v2`(2 vCore, 1 GiB), 공인 접속 꺼짐 |
| NAT | VM·DB 서브넷이 인터넷으로 송신할 때 `Public-IP`를 쓴다. 서울 사설 RDS로의 접근에는 두 클라우드 사이의 라우팅이 별도로 필요하다. |
| 접속 | 노트북 → VM 공인 IP SSH → VM에서 사설 FQDN으로 `psql` |
| 자격 증명과 state | Azure CLI로 로그인한 운영자가 Entra ID로 전용 Blob 컨테이너에 접근한다. DB 관리자 비밀번호가 포함되는 state는 팀 배포 권한으로 보호한다. |
| 환경 태그 | DR 환경의 `environment` 값은 `azure_dr` |
| 후속 | 컨테이너, Route 53 80/443 |

### 서비스 VM의 추가 SSH 접속

[vm.tf](vm.tf)의 `Pet-DR-vm-nsg`는 기존 `ssh-from-laptop` 외에 `test-min` 규칙으로 승인된 IPv4 한 개에서 들어오는 TCP 22를 허용한다. 우선순위는 120이다. 보안그룹 내부 규칙이므로 별도 import는 필요 없다. Grafana 웹 접속 권한과 독립적으로 관리한다.

운영자는 아래 주소를 확인하고 비공개 입력 `vm_ssh_extra_ip`에 CIDR 없이 넣는다. 입력 누락으로 기존 규칙이 삭제되지 않도록 기본값을 두지 않았다. 새 환경에서 추가 접속이 필요 없거나 기존 규칙을 해제할 때만 빈 문자열을 넣는다. 해제 전에는 기존 SSH 경로로 접속할 수 있는지 확인한다.

```bash
az network nsg rule show -g FINAL --nsg-name Pet-DR-vm-nsg -n test-min --query sourceAddressPrefix -o tsv
```

### Grafana 웹 접속 및 게이트웨이 진단 설정

`my_ip`는 기존 SSH와 웹 접속에 그대로 사용한다. `grafana_viewer_ip`에는 추가로 승인한 IPv4 한 개를 CIDR 없이 넣는다. Grafana VM의 NSG에서만 이 주소에 TCP 3000을 허용한다. 우선순위는 120이며 SSH 22는 열리지 않는다. 실제 IP는 비공개 입력에만 둔다. 기존 운영 규칙을 입력 누락으로 지우지 않도록 기본값을 두지 않았다. 추가 규칙을 의도적으로 해제하거나 새 환경에서 사용하지 않을 때는 빈 문자열을 명시한다.

#### Grafana 임시 공개와 복구

`grafana_public_until`을 생략하거나 `null`로 두면 기존 IP 허용 목록을 사용한다. 승인된 공개 기간에만 비공개 입력에 시간대를 포함한 RFC 3339 종료 시각을 지정한다. 종료 전 생성한 plan은 `Pet-DR-grafana-nsg`에 `grafana-temporary-public` 규칙(우선순위 130, IPv4 전체 → TCP 3000)을 포함한다. 기존 웹 규칙과 SSH 규칙은 유지된다. Grafana 웹 UI와 API가 모두 노출되므로 공개 전에 초기 관리자 암호 변경과 HTTPS 구성을 확인한다.

**종료 시각만으로 Azure 규칙이 삭제되지는 않는다.** 운영자는 종료 시각에 공유 입력을 `null`로 되돌리고 최신 입력으로 새 plan을 생성한다. 임시 규칙만 제거되는지 확인한 뒤 apply하고 기존 IP 제한으로 복구됐는지 확인한다. 조기 종료도 같은 절차를 따른다. 이전에 저장한 공개용 plan은 재사용하지 않는다.

| 진단 설정 | 수집 범위 | 기존 작업 영역의 테이블 |
|---|---|---|
| `petclinic-appgw-to-law` | Application Gateway의 HTTP 요청과 응답 | `AGWAccessLogs` |
| `petclinic-vpn-to-law` | 게이트웨이, 터널, IKE 협상 이벤트 | `AzureDiagnostics` |

두 설정은 [gateway-diagnostics.tf](gateway-diagnostics.tf)에서 DB와 같은 작업 영역을 참조한다. 로그 수집량에 따라 비용이 늘 수 있다. 게이트웨이 본체와 메트릭 설정은 유지한다.

#### 기존 운영 환경에서 처음 연결할 때

두 설정은 포털에서 이미 생성했다. 기존 NSG는 인라인 규칙을 사용하므로 별도 규칙 리소스로 가져오지 않는다. 기존 비공개 입력 파일에 `vm_ssh_extra_ip`와 `grafana_viewer_ip`를 각각 지정한다. Azure CLI에서 아래 명령으로 현재 승인한 주소를 확인할 수 있다.

```bash
az network nsg rule show -g FINAL --nsg-name Pet-DR-grafana-nsg \
  -n grafana-from-junseok --query sourceAddressPrefix -o tsv
```

해당 구독에서 기존 Azure Blob 백엔드와 비공개 `terraform.tfvars.json`을 준비하고 이 디렉터리에서 실행한다. `terraform state list`에 없는 진단 설정만 한 번씩 가져온다. import는 기존 리소스를 state에 등록한다. 첫 plan에서 같은 이름의 진단 설정을 새로 만들거나 운영 VM을 교체하려 하면 적용을 중단하고 구독, state 경로와 입력값을 확인한다.

```bash
terraform init -lockfile=readonly
terraform state list
appgw_id=$(az network application-gateway show -g FINAL -n Pet-DR-appgw --query id -o tsv)
vpn_id=$(az network vnet-gateway show -g FINAL -n Pet-DR-vpngw --query id -o tsv)
terraform import 'azurerm_monitor_diagnostic_setting.appgw[0]' "${appgw_id:?}|petclinic-appgw-to-law"
terraform import azurerm_monitor_diagnostic_setting.vpn "${vpn_id:?}|petclinic-vpn-to-law"
terraform plan
```

새 환경에서는 import를 생략한다. Application Gateway 본체를 콘솔에서 만들기 전에는 `log_application_gateway_name = null`로 두고 생성 후 이름을 입력한다. 관리 중인 이름을 null로 되돌리면 해당 진단 설정이 삭제된다. VPN 진단 설정은 Terraform이 관리하는 게이트웨이의 ID를 따른다. 두 진단 설정을 삭제하면 이후 로그 전송이 중단된다. 이미 쌓인 데이터는 작업 영역이 유지되는 동안 보존 정책을 따른다. 전체 환경을 삭제하면 작업 영역과 Grafana NSG도 삭제 대상이다.

#### Grafana 확인

`Dashboards → Azure DR → Azure DR - Log Overview`에서 네 종류의 로그 건수와 최근 기록을 확인한다. 게이트웨이 이벤트는 첫 로그가 도착하기 전에도 조회할 수 있도록 작업 영역의 시간 범위와 리소스 ID로 필터링한다. 조회 주기는 5분이며 게이트웨이 패널의 0건은 선택 기간에 일치하는 기록이 없다는 뜻이다. 별도 쿼리 오류가 없는지 확인한다. PostgreSQL의 상세 화면은 기존대로 유지한다.

새 VM은 cloud-init이 두 JSON을 배치한다. 기존 VM은 `custom_data` 변경을 무시하므로 VM 교체 없이 [로그 화면 템플릿](azure-vm-grafana/log-overview.json.tftpl)의 작업 영역·두 게이트웨이 ID를 치환한 JSON을 `/opt/observability/dashboards/log-overview.json`에 배치한다. Grafana의 파일 공급자가 30초마다 반영한다. 데이터 소스 YAML에서 `apiVersion`과 `datasources`는 각각 한 번만 정의한다. 추가 소스가 있으면 같은 목록에 넣는다.

#### 전송 확인

`law-petclinic-dr-pg`의 로그 화면 또는 Grafana의 Azure Monitor → Logs에서 조회한다. 전송 설정 직후에는 테이블 생성까지 시간이 걸릴 수 있다. 결과가 없다면 실제 요청이나 터널 이벤트 발생 여부와 진단 설정의 목적지를 함께 확인한다. 점검을 위해 운영 터널을 끊을 필요는 없다.

```kusto
search *
| extend Category=tostring(column_ifexists("Category", ""))
| where TimeGenerated >= ago(1h)
| where ($table == "AGWAccessLogs" and _ResourceId endswith "/applicationGateways/Pet-DR-appgw")
    or ($table == "AzureDiagnostics" and _ResourceId endswith "/virtualNetworkGateways/Pet-DR-vpngw"
        and Category in ("GatewayDiagnosticLog", "TunnelDiagnosticLog", "IKEDiagnosticLog"))
| summarize Events=count(), LatestUTC=max(TimeGenerated) by $table, Category
```

### 현재 운영 구성을 코드에 반영한 이유

포털과 Azure API는 지금 존재하는 자원 상태를 보여 주고, Terraform 코드는 다음 apply에서 맞추려는 설정이다. 콘솔에서 변경해도 Git이 자동으로 갱신되지는 않는다. 이번에는 운영 구성을 유지하라는 요청에 따라 실제 상태를 코드에 반영했다. 포털에 보이는 모든 설정이 항상 올바르다는 의미는 아니다.

| 대상 | 변경 전 plan에서 하려던 일 | 수정 후 |
|---|---|---|
| Application Gateway 주변 자원 | state에는 있지만 코드에 없는 네 자원을 삭제 | 같은 Terraform 주소로 네 선언을 복구하고 기존 자원을 import해 유지 |
| 서비스 VM 크기 | `Standard_D4s_v5`에서 `Standard_B2s`로 축소 | `vm_size` 기본값을 실제 크기로 설정. 다른 환경은 tfvars로 지정 가능 |
| 서비스 VM 관리 ID | 기존 시스템 할당 관리 ID 제거 | `identity { type = "SystemAssigned" }`를 선언해 유지 |
| 서비스 VM 사설 IP | 고정 할당에서 동적으로 변경 | `vm_private_ip` 기본값 `10.30.0.4`로 고정. 기존 게이트웨이 백엔드 주소 유지 |
| 서비스 VM의 80번 허용 규칙 | 기존 게이트웨이의 웹 요청 허용을 제거 | `azurerm_subnet.appgw.address_prefixes[0]`을 읽어 기존 규칙 유지 |
| Grafana VM과 권한 | 첫 부팅 설정 차이로 VM과 역할 할당 2개 교체 | `custom_data`만 `ignore_changes`로 지정. 다른 VM 속성은 계속 비교 |

`vm_size`, `vm_private_ip`는 현재 운영값을 기본값으로 사용하므로 이 두 필드는 기존 공유 입력에서 생략할 수 있다. 위의 `vm_ssh_extra_ip`와 `grafana_viewer_ip`는 각각 명시해야 한다. `appgw_subnet_cidr` 입력은 제거했다. Terraform이 관리하는 서브넷의 대역을 VM 보안그룹에서 직접 참조하므로 같은 대역을 두 곳에 적을 필요가 없다. 다른 환경에서 `vm_private_ip`를 바꿀 때는 콘솔의 Application Gateway 백엔드 주소도 함께 맞춘다.

### 게이트웨이 주변 네트워크 관리 기록 복구

2026-12-09에 다음 네 기록을 state에서 제외하면서 serial 29 → 30이 됐다. 이후 **본체만 콘솔 관리하고 주변 네트워크는 Terraform으로 관리한다는 최종 요청**에 따라 네 선언을 복구하고 실제 Azure ID로 하나씩 `terraform import`했다. serial은 30 → 34가 됐고 lineage는 유지됐다. 오래된 state 전체를 덮어쓰지 않았다.

```text
azurerm_subnet.appgw
azurerm_public_ip.appgw
azurerm_network_security_group.appgw
azurerm_subnet_network_security_group_association.appgw
```

**import는 이미 있는 자원과 Terraform 코드를 연결하는 작업이다.** 이번에는 실제 서브넷·공인 IP·보안그룹을 새로 만들거나 삭제하지 않았다. 네 관리 기록이 추가됐으며, outputs는 동일하다. import 과정에서 로그인 정보를 나타내는 data source의 ID와 Grafana VM의 `termination_notification` 상태 표현도 provider에 의해 갱신됐다. 이 갱신은 Azure VM 설정을 변경하는 apply가 아니다. 이후 전체 plan에서도 변경 0개를 확인했다.

**복구는 이미 완료했으므로 팀원이 import를 반복할 필요는 없다.** PR #146은 닫힌 상태로 유지한다. 최종 코드는 `fix/azure-dr-preserve-running-resources` 브랜치에서 별도 PR로 검토한다. 현재 main `38c427f`에는 네 선언이 없으므로 이 state에 기존 main을 그대로 apply하지 않는다. 검토·병합 시에는 최신 plan을 다시 확인한다.

새 환경에서는 Terraform으로 주변 네트워크까지 준비한 뒤 담당자가 본체·리스너·백엔드·프로브를 콘솔에서 연결한다. **전체 destroy 전에는 콘솔의 Application Gateway를 먼저 정리하거나 의존 관계를 해소해야 한다.** 본체가 사용하는 서브넷·공인 IP를 Terraform이 지우려 하면 Azure에서 사용 중인 자원으로 거부할 수 있다. 본체가 state 밖에 있다는 사실은 주변 네트워크의 삭제까지 보장하지 않는다.

### Grafana의 custom_data와 user_data 구분

**이 코드가 사용하는 것은 Azure `custom_data`다.** `local.cloudinit`에 작성한 설치 설정을 Base64로 인코딩해 VM 생성 시 전달하고 cloud-init이 처리한다. Azure `user_data`는 VM 내부에서 IMDS로 조회할 수 있는 별도 데이터 항목이며 VM을 정지하지 않고 갱신할 수 있다. 값을 바꾸는 것만으로 Grafana 설치 명령이 자동 재실행되는 기능은 아니다. 기존 주석의 `cloud-init(user_data)` 표현은 잘못되어 수정했다. [Microsoft custom data 설명](https://learn.microsoft.com/en-us/azure/virtual-machines/custom-data) · [Microsoft user data 설명](https://learn.microsoft.com/en-us/azure/virtual-machines/user-data)

```hcl
custom_data = base64encode(local.cloudinit)

# 기존 Grafana를 첫 부팅 입력 차이만으로 교체하지 않는다.
lifecycle {
  ignore_changes = [custom_data]
}
```

AzureRM의 이번 실제 plan에서 VM 교체를 유발한 속성은 `custom_data`였다. Azure `user_data`를 무시하거나 두 속성을 서로 바꾸는 수정이 아니다.

같은 코드에서 이 `lifecycle` 블록만 임시로 빼고 실제 Azure plan을 비교했다. 검증 후 코드는 복원했으며 apply하지 않았다.

| 비교 조건 | 추가 | 변경 | 삭제 | 의미 |
|---|---:|---:|---:|---|
| `ignore_changes = [custom_data]` 유지 | 0 | 0 | 0 | 기존 Grafana와 역할 할당 유지 |
| 위 설정만 제거 | 3 | 0 | 3 | Grafana VM과 역할 할당 2개를 삭제한 뒤 다시 생성 |

제거한 경우 VM의 교체 사유는 `custom_data`, 역할 할당의 교체 사유는 VM 신원인 `principal_id`였다. Application Gateway 때문에 필요한 설정이 아니라 **현재 Grafana를 교체하지 않고 유지하기 위한 선택**이다.

Grafana의 교체 원인은 기존 state의 첫 부팅 스크립트와 현재 코드 사이의 Windows/Linux 줄바꿈 차이, 데이터소스 내용 차이였다. state의 초기 설정에는 현재 템플릿에 없는 Prometheus·Loki 데이터소스 내용도 있었다. 이것은 최초 설치 입력값의 비교이며 **현재 VM 디스크에 저장된 설정까지 조사한 결과는 아니다.**

`ignore_changes = [custom_data]`는 기존 VM을 보존하기 위한 제한적인 선택이다. **이후 설치 스크립트를 수정해도 기존 VM에는 자동 반영되지 않는다.** 기존 Grafana 설정 변경은 담당자가 별도 배포 절차로 진행해야 한다. VM을 새로 생성할 때는 저장소의 현재 스크립트를 사용하므로, 이번 PR만으로 기존 VM 내부 설정·대시보드까지 완전히 재구축할 수 있다고 보장하지 않는다. `ignore_changes = all`이나 `prevent_destroy`는 추가하지 않았다.

### 실제 Azure plan 검증 결과

2026-12-09, Terraform 1.12.2 / AzureRM 5.15.0, `ba005` 개인 Azure 로그인, 구독 `b560586a-65a7-4ad6-9301-a7ae749b0155`로 확인했다. 기존 Blob state와 같은 Blob에서 다운로드한 공유 tfvars를 사용했다.

- state 제외 전 main `38c427f`: 추가 3개·변경 3개·삭제 7개. 추가·삭제에는 Grafana VM과 역할 할당 2개의 교체가 포함된다.
- state 제외 후 같은 main `38c427f`: 추가 3개·변경 3개·삭제 3개. 네트워크 네 자원의 삭제는 없어졌지만 VM 설정 변경과 Grafana 교체는 남는다.
- 네트워크 네 자원을 재import한 state serial 34 + 최신 작업 브랜치: **추가 0개·변경 0개·삭제 0개**, `plan -detailed-exitcode` 종료 코드 0.
- `terraform fmt -check -recursive infra`, Azure `terraform validate` 통과.
- 운영 자원의 `apply`·`destroy`는 실행하지 않았다. 위 네 자원의 state 제외 후 재import까지 완료했으며, state 원문 직접 편집이나 과거 state 전체 복원은 하지 않았다. plan은 Azure provider 자동 등록을 끈 환경(`ARM_RESOURCE_PROVIDER_REGISTRATIONS=none`)에서 수행했다.

state 제외·복구 내역과 전체 변경 목록, 코드 수정 이유는 [이슈 #147](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/issues/147)에 기록했다. 현재 main에는 네트워크 선언 누락, VM 변경과 Grafana 교체 문제가 남아 있다. 이번 검증은 수정 브랜치 기준이며 main 적용 승인으로 해석하지 않는다.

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
