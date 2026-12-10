# Azure DR 1단계 — 장애 원인을 찾을 로그 모으기

AWS 장애 후 Azure로 전환했는데 보호자 조회가 실패하면, 접속 요청이 게이트웨이에서 막혔는지, WAS에서 DB 연결이 실패했는지, VPN이 끊겼는지 확인할 기록이 필요하다. 이 변경은 그 기록을 기존 `law-petclinic-dr-pg` Log Analytics로 모을 준비를 한다. Log Analytics는 로그 저장·검색 장소이며 Grafana는 이 기록을 조회하는 화면이다.

**PR 작성 단계다. 운영 apply와 실제 로그 수신 시험은 하지 않았다.** 아래의 기존 운영 조회 결과와 새 코드의 적용 후 동작을 구분해서 읽는다. DB 복제 상태 검사, 경보 조건, Slack 연결은 후속 PR의 범위다.

## 1. 운영에서 실제 확인한 것

2026-12-10, 구독 `b560586a-65a7-4ad6-9301-a7ae749b0155`의 `FINAL`을 읽기 전용으로 확인했다.

| 대상 | 조회 결과 | 이번 변경 |
|---|---|---|
| `Pet-DR-appgw` | Standard_v2, 진단 설정 없음 | 접속 로그를 기존 Log Analytics로 전송하는 진단 설정 추가 |
| `Pet-DR-vpngw` | 진단 설정 없음 | 게이트웨이·터널·IKE 연결 협상 로그 전송 추가 |
| 서비스 VM `Pet-DR-vm` | 설치된 VM 확장 목록이 비어 있음 | Azure Monitor Agent 확장, 수집 규칙, 규칙과 VM의 연결 추가 |
| PostgreSQL | `pg-to-law`에서 `PostgreSQLLogs` 활성화 | 기존 설정 유지. 중복 수집하지 않음 |
| state용 Blob | `tfstate-access-log`에서 읽기·쓰기·삭제 로그 활성화 | 기존 설정 유지. 서비스 state에 새로 가져오지 않음 |
| 기존 Log Analytics | 보존 기간 30일 | 저장소와 보존 기간 유지 |

최근 24시간 집계에서 `PGSQLServerLogs` 22,125건, `StorageBlobLogs` 35건을 확인했다. 이는 조회 시점의 수신 증거이며 계속 같은 양이 들어온다는 뜻은 아니다. SQL·파일 내용은 출력하거나 PR에 첨부하지 않았다.

현재 계정의 `Storage Blob Data Contributor`는 `tfstate` 컨테이너에 부여돼 있다. 실제 입력 경로는 **`tfstate/petclinic/azure-dr/terraform.tfvars.json`**이며 다운로드와 JSON 검증에 성공했다. 최초에 `tfinputs`라는 다른 컨테이너를 조회해 받은 거부 오류는 실제 파일의 읽기 불가를 의미하지 않았다. 권한이나 Blob 파일은 변경하지 않았다.

## Grafana에서 지금 보는 것과 앞으로 볼 것

Grafana는 로그를 저장하는 창고가 아니라 Log Analytics와 Azure Monitor의 값을 읽어 보여주는 화면이다. 아래는 **저장소에 정의된 대시보드** 기준이다. 실행 중인 Grafana의 화면·수동 추가 패널까지 이번에 확인한 것은 아니다.

| 대상 | 현재 수집 또는 코드 상태 | Grafana에서 확인하는 목적 |
|---|---|---|
| DB CPU 사용률 | 기존 `Azure DR PostgreSQL` 대시보드의 `cpu_percent` 패널. 로그가 아닌 Azure Monitor 메트릭 | 보호자 조회가 느릴 때 DB 과부하인지 확인 |
| DB 오류·교착 상태 | 기존 `ERROR · FATAL · deadlock` 패널이 `PGSQLServerLogs` 조회 | 진료 조회·등록이 실패하거나 서로의 작업을 기다리는 원인 확인 |
| 1초 이상 SQL | 기존 `1초 이상 duration` 패널. 서버에 1,000ms 기준이 설정됨 | 어떤 DB 작업이 오래 걸리는지 확인 |
| Blob 읽기·쓰기·삭제 | Log Analytics에 수집 중. 기존 대시보드에 전용 패널 없음 | state·tfvars 접근 추적 |
| AppGateway·VPN | 이번 PR에서 로그 전송 설정 추가 | 요청 실패 위치·터널 끊김 원인 확인 |
| 서비스 VM 운영체제 | 이번 PR에서 Agent·DCR 추가 | 메모리 부족 종료나 시스템 오류 확인 |
| WEB·WAS | 이번 PR에서 수신 규칙 준비. 배포 담당자의 stdout/stderr → Syslog 연결 필요 | 웹 서버 오류·WAS DB 연결 실패 확인 |

기존 Grafana의 Azure Monitor 데이터 소스와 읽기 권한은 같은 Log Analytics를 대상으로 한다. 향후 같은 저장소의 새 테이블을 Explore에서 조회하거나 패널로 만들 수 있다. **이번 PR은 새 대시보드 패널을 만들지 않는다.** 새 로그가 저장됐다고 기존 DB 대시보드에 자동으로 새 패널이 생기지는 않는다. Grafana 프로그램 자체의 오류 로그 수집, Grafana VM의 Agent 설치도 이번 범위가 아니다.

## 2. 무엇이 왜 바뀌나

### 2-1. Application Gateway 본체는 콘솔 관리 유지

기존에는 로그 전송 설정이 없어 502 오류가 나도 Log Analytics에서 접속 경로를 확인할 수 없었다. 이름으로 기존 게이트웨이를 **조회**하고 그 ID에 로그 설정만 붙인다.

```diff
 # 기존: Application Gateway 본체는 콘솔 관리, Terraform에는 주변 네트워크만 있음
+data "azurerm_application_gateway" "logs" {
+  count               = var.log_application_gateway_name == null ? 0 : 1
+  name                = var.log_application_gateway_name
+  resource_group_name = data.azurerm_resource_group.this.name
+}
+# 조회한 ID를 자식 모듈에 전달한다. 본체를 생성하거나 import하지 않는다.
```

자식 모듈의 핵심은 다음과 같다.

```hcl
# 진단 설정은 서비스의 로그를 어디로 보낼지 정하는 설정이다.
target_resource_id             = var.application_gateway_id
log_analytics_workspace_id     = var.log_analytics_workspace_id
log_analytics_destination_type = "Dedicated"

enabled_log {
  category = "ApplicationGatewayAccessLog"
}
```

요청 경로, 응답 코드, 백엔드와 처리 시간을 `AGWAccessLogs`에서 확인한다. 현재 Standard_v2는 WAF를 사용하는 구성으로 확인되지 않아 WAF 로그는 추가하지 않는다. CPU·요청 수 같은 메트릭을 이 저장소에 중복 복사하는 `AllMetrics`도 추가하지 않는다.

기존 PROD 입력은 기본 이름 `Pet-DR-appgw`를 쓰므로 tfvars 수정이 필요 없다. 다른 환경에서 본체를 아직 만들지 않았다면 `log_application_gateway_name = null`로 둔다. 콘솔 담당자가 본체를 만든 뒤 해당 이름으로 바꾸고 다시 plan한다. 이름을 지정했는데 해당 게이트웨이가 없다면 조회가 실패하므로 잘못된 대상으로 조용히 넘어가지 않는다.

### 2-2. VPN이 끊긴 이유 확인

```diff
 # 기존: VPN Gateway와 AWS 연결은 있으나 로그 전송 설정 없음
+enabled_log { category = "GatewayDiagnosticLog" }
+enabled_log { category = "TunnelDiagnosticLog" }
+enabled_log { category = "IKEDiagnosticLog" }
```

예를 들어 Azure에서 신규 보호자가 보이지 않을 때 터널 끊김 기록과 인증·암호화 협상 오류를 확인한다. 이는 네트워크 원인을 찾는 기록이며 **DB 복제가 정상인지 직접 검사하는 기능은 아니다.** 현재 사용하지 않는 BGP·사용자 PC용 P2S 로그까지 함께 켜지 않는다.

### 2-3. 서비스 VM 내부의 로그를 가져올 수집기 추가

```diff
 # 기존: 서비스 VM에는 시스템 할당 관리 ID가 있지만 로그 수집 확장은 없음
+resource "azurerm_virtual_machine_extension" "monitor_agent" {
+  name               = "AzureMonitorLinuxAgent"
+  virtual_machine_id = var.service_vm_id
+  publisher          = "Microsoft.Azure.Monitor"
+  type               = "AzureMonitorLinuxAgent"
+  # 기존 VM에 수집기를 설치한다. 첫 부팅 입력이나 디스크를 변경하지 않는다.
+  # 버전과 자동 갱신 설정은 log-collection/service-vm.tf에서 관리한다.
+}
```

위 diff는 변경 설명용 발췌다. 실행할 전체 코드는 [service-vm.tf](../infra/envs/azure-dr/log-collection/service-vm.tf)에 있다.

수집기만 설치하면 어떤 로그를 보낼지 알 수 없다. 따라서 **수집 규칙(DCR)**과 **서비스 VM에 그 규칙을 연결하는 자원**도 만든다. DCR은 '이 VM의 이 종류 로그를 이 저장소에 보내라'라는 설정이다.

- 운영체제: `kern`, `daemon`, `syslog`의 Warning 이상. 메모리 부족으로 프로세스가 종료되는 상황이나 시스템 오류를 찾는 용도다. 모든 시작·종료 기록을 보장하는 설정은 아니다.
- WEB: `local0`의 Info 이상.
- WAS: `local1`의 Info 이상.
- 저장 위치: 기존 Log Analytics의 `Syslog` 테이블.

`local0`·`local1`은 서버 내부 로그 분류 이름이다. 포트 번호나 새 서버가 아니다. 수집기는 기존 VM 관리 ID로 인증한다. 별도의 DB 비밀번호나 Log Analytics 공유 키를 넣지 않는다. 서버 안의 rsyslog 서비스가 동작해야 하며 Azure Monitor로 나가는 HTTPS 통신이 가능해야 한다. 인터넷에서 받는 수집용 포트를 새로 열지 않는다.

## 3. WEB·WAS 연결은 배포 담당자가 해야 한다

현재 `petclinic-app` main의 WAS `logback.xml`은 ConsoleAppender로 stdout에 출력한다. WEB은 Nginx 컨테이너를 사용한다. 확인한 APP·Kubernetes main에는 **Azure 서비스 VM의 실제 운영 배포 설정**이 없어, 현재 실행 중인 컨테이너의 로그 드라이버를 저장소만으로 확정하지 않았다.

**따라서 이 PR만 apply해도 WEB·WAS 로그가 자동으로 들어온다고 설명하면 안 된다.** 인프라 담당자가 수집 경로를 준비한 다음, Azure 배포 담당자가 운영 Compose 또는 docker run 설정에 로그 전달을 추가해야 한다. 실행 중인 컨테이너를 이 PR에서 재시작하거나 변경하지 않는다.

Docker Compose로 배포한다면 기존 서비스의 이미지·포트·환경변수는 그대로 두고 아래 `logging` 항목을 합친다. 서비스 이름은 실제 배포 파일의 이름을 사용한다. 이 예시 전체를 새 배포 파일로 실행하지 않는다.

```yaml
services:
  web:  # 실제 WEB 서비스 이름에 맞춘다.
    logging:
      driver: syslog
      options:
        syslog-address: "unixgram:///dev/log"
        syslog-facility: "local0"
        tag: "petclinic-web"
        mode: "non-blocking"
        max-buffer-size: "4m"
  was:  # 실제 WAS 서비스 이름에 맞춘다.
    logging:
      driver: syslog
      options:
        syslog-address: "unixgram:///dev/log"
        syslog-facility: "local1"
        tag: "petclinic-was"
        mode: "non-blocking"
        max-buffer-size: "4m"
```

Docker가 컨테이너의 stdout/stderr를 호스트의 `/dev/log`로 보낸다. 해당 소켓과 rsyslog가 동작하는지 먼저 확인한다. 앱이 stdout 대신 파일에만 기록한다면 이 방식으로 그 파일은 수집되지 않으므로 로그 출력 방식부터 맞춰야 한다.

`non-blocking`은 로그 전송 지연 때문에 진료 요청 처리까지 기다리지 않게 하는 선택이다. 버퍼가 가득 차면 로그가 유실될 수 있으므로 회계·진료 감사 기록의 무손실 보관 수단으로 쓰지 않는다. 로깅 옵션은 기존 컨테이너에 자동 적용되지 않는다. 담당자가 배포 시간에 컨테이너를 재생성해야 하며, 단일 VM에서는 서비스 중단 가능성을 고려한다. 호스트 Docker 전체의 기본 로깅 설정을 변경하거나 데몬을 재시작할 필요는 없다.

WAS 로그 본문의 ERROR와 Syslog의 심각도는 같지 않을 수 있다. stdout으로 나온 ERROR 문장도 Info로 전달될 수 있어 Info부터 수집한다. 이후 경보에서는 메시지 내용까지 보고 조건을 정해야 한다. 비밀번호·토큰·진료 내용 본문은 애플리케이션 로그에 남기지 않고, 운영에서 불필요한 DEBUG 출력이 있는지는 APP 담당자가 확인한다.

## 4. 적용 순서와 담당자

1. **인프라 담당자:** PR의 코드 검사와 실제 Azure plan을 확인한다. 기존 자원에 설치된 다른 수집기·진단 설정이 없는지 다시 확인한다. 적용 시점에 이미 같은 이름의 설정이 있다면 중복 생성하지 말고 기존 관리 주체부터 확인한다.
2. **인프라 담당자:** 승인 후 Terraform apply로 진단 설정·Agent·DCR·VM 연결을 만든다. 이번 작업에서는 이 단계를 실행하지 않았다.
3. **Azure 배포 담당자:** 서비스 VM의 rsyslog와 `/dev/log`를 확인하고, 실제 WEB·WAS 배포 설정에 위 로그 연결을 반영한다. 게이트웨이 본체 담당자는 리스너·백엔드 구성을 바꿀 필요가 없다.
4. **공동 확인:** 정상 웹/API 요청과 아래 수집 확인 메시지로 Log Analytics 도착을 확인한다. 장애를 일부러 발생시키거나 VPN을 끊을 필요는 없다.
5. **후속 PR:** 복제 상태 조회와 수집기 중단 감시, 그 뒤 경보·Slack 연결을 구성한다. 로그 수집만으로 Slack 메시지가 생기지는 않는다.

## 5. 적용 후 수신 확인 명령과 쿼리

아래 명령은 **향후 적용 후 담당자가 실행할 절차**이며 이번 PR 작성 중 실행하지 않았다.

서비스 VM에서 수집 경로만 확인한다. 이 테스트는 실제 WAS의 오류가 아니며, 실제 컨테이너 로그도 별도로 확인해야 한다.

```bash
systemctl is-active rsyslog
test -S /dev/log
logger -p local0.info -t petclinic-web "petclinic-log-collection-check"
logger -p local1.info -t petclinic-was "petclinic-log-collection-check"
```

Log Analytics에서 실행한다. 수집 지연을 고려해 잠시 후 다시 조회한다. 새 테이블은 최초 수신 전에는 아직 없을 수 있다.

```kusto
Syslog
| where TimeGenerated > ago(30m)
| where Facility in ("local0", "local1")
| where SyslogMessage contains "petclinic-log-collection-check"
| project TimeGenerated, Computer, Facility, ProcessName, SyslogMessage
```

실제 웹/API 요청 후 게이트웨이 요청 수와 응답 코드를 확인한다.

```kusto
AGWAccessLogs
| where TimeGenerated > ago(30m)
| summarize Requests=count() by HttpStatus, bin(TimeGenerated, 5m)
```

VPN은 상태 변화가 없으면 특정 종류의 새 로그가 적거나 없을 수 있다. 로그 0건만 보고 연결 정상 또는 장애라고 판단하지 않는다. VPN 연결 상태·트래픽 메트릭은 별도로 확인한다.

```kusto
AzureDiagnostics
| where TimeGenerated > ago(24h)
| where ResourceProvider == "MICROSOFT.NETWORK"
| where Category in ("GatewayDiagnosticLog", "TunnelDiagnosticLog", "IKEDiagnosticLog")
| summarize Records=count(), LastSeen=max(TimeGenerated) by Category, Resource
```

수집기 생존 기록도 확인한다. Heartbeat가 온다고 WEB·WAS 로그 연결까지 정상인 것은 아니다.

```kusto
Heartbeat
| where TimeGenerated > ago(30m)
| where Computer =~ "Pet-DR-vm"
| summarize LastSeen=max(TimeGenerated) by Computer
```

## 6. 운영·삭제·재구축에 미치는 영향

- 새 Terraform 관리 자원은 **AppGateway 진단 설정 1개, VPN 진단 설정 1개, VM 확장 1개, DCR 1개, DCR 연결 1개**다. 이것은 코드 선언 수이며 실제 운영 plan 결과가 아니다. 게이트웨이 이름을 null로 두면 진단 설정 1개가 빠진다.
- 기존 VM 본체·디스크·첫 부팅 입력·AppGateway 리스너·백엔드·VPN 연결·DB 설정은 이 PR에서 수정하지 않는다. 다만 실제 적용 시점의 운영 차이는 반드시 plan으로 확인한다.
- 수집기 설치·자동 갱신은 VM 내부에 영향을 주고 CPU·메모리를 사용한다. 추가 로그 수집량에 따라 Log Analytics 요금과 VM의 로컬 로그 사용량이 늘어난다. 기존 보존 기간은 30일이다.
- 새 모듈만 제거하면 로그 전송 설정과 수집기·규칙이 제거된다. 기존 VM·게이트웨이는 제거 대상이 아니다. 이미 저장된 로그는 기존 Log Analytics의 보존 정책을 따른다.
- **azure-dr 전체를 destroy하면 기존 코드가 관리하는 VM·DB·Log Analytics 등도 대상이다.** 이번 모듈이 기존 로그 저장소를 삭제로부터 보호하지는 않는다. 콘솔 관리 AppGateway 본체는 이 모듈의 관리 대상이 아니지만, 기존 Terraform 관리 네트워크 삭제는 게이트웨이의 참조 때문에 실패할 수 있다.
- 재구축하면 Terraform이 새 VM·VPN·Log Analytics의 ID를 모듈에 전달한다. 콘솔 담당자는 AppGateway 본체를 준비해야 하고, 배포 담당자는 새 VM에도 WEB·WAS 로그 전달 설정을 반영해야 한다. 삭제된 VM의 로컬 로그가 자동 복원되지는 않는다.

## 7. 검증 범위

Terraform 1.12.2와 잠금 파일의 AzureRM 5.15.0을 사용한다. `init -backend=false -lockfile=readonly`, `validate`, `fmt`와 GitHub CI를 확인한다. **사용자가 이번 작업을 코드 검증·PR 작성 및 tfvars 읽기 확인으로 제한했으므로 운영 plan·apply·state 변경은 실행하지 않는다.** 정적 검증 통과와 운영 적용 가능 판정은 다르다.

## 근거

- [Azure Application Gateway 로그](https://learn.microsoft.com/en-us/azure/application-gateway/application-gateway-diagnostics)
- [Azure Monitor Agent의 Syslog 수집](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/data-collection-syslog)
- [Docker Syslog 드라이버](https://docs.docker.com/engine/logging/drivers/syslog/)
- [Docker 비동기 로깅의 유실 가능성](https://docs.docker.com/engine/logging/configure/)
- [Azure VPN 로그](https://learn.microsoft.com/en-us/troubleshoot/azure/vpn-gateway/troubleshoot-vpn-with-azure-diagnostics)
