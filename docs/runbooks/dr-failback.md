# Azure → AWS Failback 및 다음 DR 테스트 준비

작성 기준: 2026-12-14. AWS → Azure 통합 Failover 이후 AWS 운영으로 복귀하는 순서다.

> **Failback은 DNS만 AWS로 돌리는 작업이 아니다.** Azure의 새 데이터를 보존하고, 한쪽만 쓰기 가능한 상태를 유지하며, AWS 서비스와 AWS→Azure 복제를 정상화하는 작업이다.

이 문서는 실행 순서를 설명하는 런북이다. **Failback 전용 Lambda·원클릭 자동 원복은 아직 구현되어 있지 않다.** 기존 시작 Lambda에 임의의 `failback` JSON을 넣지 않는다. 기존 Failover 실행을 Redrive해 원복하지 않는다.

## 1. 원하는 최종 상태

| 대상 | Failback 완료 기준 |
| --- | --- |
| 업무 데이터 | Azure에서 발생한 업무 변경이 보존되고 AWS와 일치 |
| AWS DB | `petclinic_app` LOGIN, WAS의 Proxy 연결 정상 |
| Azure DB | `petclinic_sub` 활성, AWS→Azure 복제 정상 |
| 서비스 DNS | 최초 백업의 AWS CloudFront A·AAAA 복원 |
| AWS 서비스 | 화면·API 정상, 실제 AWS 경로 확인 |
| Azure Web·WAS | 중단, 부팅만으로 업무 쓰기가 다시 열리지 않음 |
| Gateway | `Pet-DR-appgw` 삭제, 고정 공인 IP는 보존 |
| VM | `Pet-DR-vm` 할당 해제(deallocated), 디스크·캐시 이미지 보존 |
| 테스트 작업 | 결과 보관 후 해당 사고의 종료된 Managed Run Command 정리 |
| 사고 잠금 | 안전한 복구 확인 후 해제, 기록은 보관 |

## 2. 전체 실행 순서

```text
사람: Failback 시작·서비스 중단 구간 확인
  ↓
현재 실행·DNS·VM·DB 차단·복제 상태 확인
  ↓
진행 중 DR 실행 중지, 원격 작업 종료 여부 확인
  ↓
Azure Web·WAS 및 다른 업무 쓰기 주체 중단
AWS 업무 계정 차단은 유지
  ↓
양쪽 데이터·복제 위치·시퀀스 확인 및 백업
  ↓
양쪽 데이터가 같은가?
  ├─ 같음: 데이터 복사 생략
  └─ 다름: Azure 변경의 AWS 복귀 계획·검증 후 반영
           충돌이 있으면 중단, 임의 덮어쓰기 금지
  ↓
AWS 시퀀스 확인·필요 시 보정
  ↓
기존 구독·슬롯의 재사용 가능성 확인
AWS→Azure 복제 재준비·재개·오류/데이터 검증
  ↓
AWS petclinic_app LOGIN 복구
  ↓
AWS WAS·Proxy·API 검증
  ↓
최초 DNS 백업 기반 AWS A·AAAA 복구안 검토·승인
  ↓
Route 53 변경 → INSYNC → 공개 DNS·AWS HTTPS 확인
  ↓
사고 기록·원격 작업 결과 보관
사고 잠금 해제·종료된 테스트 작업 정리
  ↓
Gateway 삭제 — 고정 IP·DB·네트워크 유지
  ↓
VM 할당 해제 — 반드시 원격 작업 정리 후 수행
  ↓
최종 상태 확인·다음 DR 테스트 준비 완료
```

**Azure 앱을 멈춘 뒤 AWS로 복귀하는 동안 서비스 중단 구간이 발생할 수 있다.** 중단 없는 전환은 별도의 역복제·트래픽 제어 설계가 필요하다.

## 3. 대상 식별

아래 값은 프로젝트의 식별 정보다. 실행 전 실제 리소스와 대조한다. 오래된 사고번호·IP를 그대로 재사용하지 않는다.

| 항목 | 프로젝트 대상 |
| --- | --- |
| AWS 계정 | `723926525504` |
| DR 제어 리전 | `us-east-1` |
| AWS RDS·EKS 리전 | `ap-northeast-2` |
| 도메인 | `mission-critical.site` |
| Hosted Zone | `Z0794717334HPCEGOLYUD` — 현재 존 확인 필요 |
| RDS | `petclinic-db` |
| Azure 구독 | `b560586a-65a7-4ad6-9301-a7ae749b0155` |
| 리소스 그룹 | `FINAL` |
| Azure VM / Gateway | `Pet-DR-vm` / `Pet-DR-appgw` |
| 고정 공인 IP 리소스 | `Pet-DR-appgw-pip` |
| 업무 계정 / 복제 계정 | `petclinic_app` / `petclinic_azure` |
| 구독 / Publication | `petclinic_sub` / `petclinic_pub` |

## 4. 단계별 실행·판정

### Step 1. 현재 상태와 진행 중 실행 확인

확인할 것:

1. 해당 사고의 통합 Step Functions 실행 ARN과 최종 상태.
2. 다른 통합·독립 DB 실행이 RUNNING인지.
3. VM의 실행 상태와 Gateway의 생성·삭제 진행 상태.
4. 현재 A·AAAA가 Azure인지 AWS인지.
5. 최초 DNS 백업의 전체 레코드 객체와 시각.
6. `petclinic_app` 로그인 상태, Azure 구독·복제 워커 상태.
7. 운영 apply·이미지 갱신·다른 DR 작업이 동시에 실행되지 않는지.

실행 중 DR은 먼저 중지한다. SUCCEEDED 실행을 다시 시작하거나 Redrive하지 않는다.

**Step Functions 중지는 이미 수행한 DB·앱·DNS 변경을 되돌리지 않으며, VM의 원격 프로세스가 함께 종료됐다는 보장도 없다.** 실제 Managed Run Command 상태와 DB 작업 잠금을 확인한다. 진행 중 SQL 작업과 원복 작업을 겹치지 않는다.

### Step 2. Azure 업무 쓰기 중단

Azure VM은 아직 켜둔다. DB 확인·백업·원격 작업 정리에 사용한다.

승인된 중단 구간에 Azure VM의 Bash에서 실행할 앱 중단 명령:

```bash
sudo docker stop --time 30 petclinic-web petclinic-was
sudo docker ps --format 'table {{.Names}}\t{{.Status}}'
```

- 두 업무 컨테이너가 실제로 중단됐는지 확인한다.
- Azure DB에 직접 쓰는 다른 배치·관리 도구·사용자도 중단한다.
- 남은 업무 세션과 미결 트랜잭션을 확인한다. 관리자·복제 세션을 무차별 종료하지 않는다.
- Azure 앱이 관리자 `petclinic`을 함께 사용한다면 그 관리자 전체를 NOLOGIN으로 바꾸지 않는다. 실제 쓰기 경로를 식별해 통제한다.
- AWS의 `petclinic_app`은 이 단계에서 NOLOGIN을 유지한다. 다른 AWS 업무 쓰기 주체도 통제한다.
- VM 재부팅만으로 Azure 앱이 자동 재시작하지 않는지 확인한다.

### Step 3. 데이터 대조와 백업

쓰기 중단 상태에서 다음 9개 업무 테이블의 **행 수와 내용 해시**를 비교한다.

```text
owners, pets, roles, specialties, types,
users, vet_specialties, vets, visits
```

[probe.py](../../infra/envs/aws-prod/dr-failover/db/src/probe.py)의 `data_snapshot`은 읽기 전용 스냅샷에서 행 내용을 정규화해 해시한다. 이 파일은 공통 함수이며 그 자체가 Failback 실행 명령은 아니다.

- 건수만 같다고 데이터가 같다고 판정하지 않는다.
- 복제 대상 밖의 테이블·DDL·권한·설정이 변경됐다면 별도 검증한다.
- AWS·Azure 각각의 DB dump와 복원 가능 여부, 구독·슬롯·시퀀스 상태를 보관한다.
- 비밀번호·전체 접속 문자열을 로그에 출력하지 않는다. 백업은 접근 제한된 위치에 보관한다.

**분기 A — 양쪽 데이터가 이미 같음**

업무 데이터 복사·삭제 없이 Step 4로 진행한다. 이전 원복에서는 이 경우였고, 기존 업무 행을 삭제하지 않았다. 새로 등록한 보호자 등의 데이터가 이미 양쪽에 있으면 그 데이터를 그대로 보존한다.

**분기 B — Azure에서 새 쓰기가 발생해 다름**

AWS의 업무 쓰기 차단과 Azure 앱 중단을 유지한다. 아래를 결정·검증한 뒤에만 다음 단계로 간다.

1. Azure에서 추가·수정·삭제된 행과 AWS에서 독립적으로 변경된 행 식별.
2. 양쪽에서 같은 키를 변경했다면 업무 기준에 따른 충돌 해결.
3. 승인한 Azure 변경을 AWS에 되돌리는 데이터 복귀 계획 수립.
4. 데이터·외래 키·IDENTITY·권한·시퀀스의 영향 검토와 백업 확보.
5. 반영 후 양쪽 내용 재대조.
6. 기존 AWS→Azure 슬롯이 해당 반영을 다시 전송할 때 중복·충돌이 없는지 확인.

**기존 AWS→Azure 구독을 ENABLE하는 것만으로 Azure→AWS 데이터가 복귀하지 않는다.** 전체 `pg_restore --clean`, 업무 테이블 TRUNCATE, 슬롯 강제 진행은 이 런북의 자동 실행 절차가 아니다. 분기 B는 현재 별도 자동화가 없어 데이터별 검토가 필요하다.

### Step 4. AWS 자동 ID 시퀀스 검증·보정

행 데이터가 같아도 Failover 후 양쪽 시퀀스는 다를 수 있다. PostgreSQL 16 논리 복제는 시퀀스 상태를 복제하지 않으므로 별도 확인한다. [PostgreSQL 16 공식 문서](https://www.postgresql.org/docs/16/logical-replication-restrictions.html)

각 업무 ID 컬럼에 연결된 실제 시퀀스를 조회한다. 시퀀스 이름·대상 테이블 수를 추측해 고정하지 않는다.

확인값:

- AWS 테이블의 최대 ID와 시퀀스 last_value·is_called.
- Azure 테이블의 최대 ID와 시퀀스 last_value·is_called.
- 증가폭·순환 여부.

이전 원복에서는 증가폭 1·비순환 시퀀스에 대해 양쪽 최대 ID와 현재 시퀀스 값을 비교하고, **AWS 값이 뒤처진 경우에만 충분히 높은 값으로 올렸다.** 정상 값을 낮추지 않는다. 빈 테이블·미사용 시퀀스·특수 증가폭은 별도로 판단한다.

`setval` 변경은 일반 업무 행 변경과 달리 단순 ROLLBACK으로 되돌릴 수 있다고 가정하면 안 된다. 보정 전 상태와 변경 내역을 보관한다.

### Step 5. AWS→Azure 복제 재준비·재개

먼저 다음을 확인한다.

- 구독 `petclinic_sub`와 Publication `petclinic_pub`의 실제 존재·대상 테이블.
- 논리 복제 슬롯의 존재·상태와 필요한 WAL 보존 여부.
- 기존 슬롯에 남은 미적용 변경과 현재 양쪽 데이터의 관계.
- 구독 접속 대상이 현재 AWS RDS writer인지.
- 복제 사용자 `petclinic_azure` 인증·VPN/네트워크 연결.

RDS 재기동·클래스 변경 등으로 writer의 사설 IP가 바뀔 수 있다. 과거 IP를 문서에서 복사해 고정하지 않는다. 접속 문자열을 바꿔야 한다면 기존 비밀정보·슬롯·구독을 보존하고 변경 내용을 검토한다.

기존 슬롯 재사용이 안전하다는 확인 후, **Azure DB 관리자 연결에서만** 실행하는 변경 SQL:

```sql
ALTER SUBSCRIPTION petclinic_sub ENABLE;
```

이 명령만으로 성공 처리하지 않는다. 다음을 확인한다.

| 위치 | 확인 |
| --- | --- |
| Azure | subenabled=true |
| Azure | 구독 적용 워커 기동·대상 테이블 준비 상태 |
| AWS | petclinic_azure의 해당 구독 연결이 streaming |
| Azure | apply_error_count·sync_error_count가 재개 전보다 증가하지 않음 |
| 양쪽 | 업무 데이터가 정합하며 복제 진행 위치가 정상 전진 |

WAL 유실·슬롯 손상·중복 키·재적용 충돌이 있으면 AWS 업무 쓰기를 열지 않는다. 재동기화 계획이 필요하다. **워커 1개나 streaming만으로 무손실을 보장하지 않는다.**

조회 SQL 예시 — 각각 해당 서버의 관리자 연결에서 수행:

```sql
-- Azure
SELECT subname, subenabled
FROM pg_subscription
WHERE subname = 'petclinic_sub';

SELECT subname, pid, relid, received_lsn, latest_end_lsn
FROM pg_stat_subscription
WHERE subname = 'petclinic_sub';

SELECT subname, apply_error_count, sync_error_count
FROM pg_stat_subscription_stats
WHERE subname = 'petclinic_sub';
```

```sql
-- AWS
SELECT usename, application_name, state
FROM pg_stat_replication
WHERE application_name = 'petclinic_sub';
```

### Step 6. AWS petclinic_app 접근 차단 해제

선행 조건은 Azure 업무 쓰기 중단, 데이터 복귀·시퀀스 검증 완료, 복제 재개 정상이다.

- 사고 시작 시 저장한 계정 상태와 현재 역할 OID를 비교한다.
- 원래 LOGIN 가능했던 동일 `petclinic_app` 역할인지 확인한다.
- 같은 이름으로 재생성된 역할이나 사고 시작 전부터 NOLOGIN이었던 역할을 임의 개방하지 않는다.

조건 충족 후 **AWS RDS 관리자 연결에서만** 실행:

```sql
ALTER ROLE petclinic_app LOGIN;

SELECT rolname, oid, rolcanlogin
FROM pg_roles
WHERE rolname = 'petclinic_app';
```

AWS IAM 사용자·Role을 변경하는 명령이 아니다. `petclinic` 관리자와 `petclinic_azure` 복제 계정을 변경하지 않는다. 현재 통합 Failover는 SG를 제거하지 않으므로 SG 복원을 위해 일반 Terraform apply를 실행할 필요는 없다. 과거 다른 SG 차단 방식까지 혼용했다면 실제 차단 내역을 별도로 확인한다.

### Step 7. DNS 변경 전 AWS 서비스 확인

- RDS Proxy 대상 AVAILABLE.
- 실제 트래픽 대상 WAS Deployment·Service의 준비 상태.
- WAS가 Proxy + petclinic_app + IAM 인증을 사용하는지.
- AWS 경로를 명시해 API를 조회했을 때 정상 응답하는지.
- AWS 정적 화면과 API 연결이 정상인지.

**공개 DNS가 아직 Azure라면 도메인의 HTTP 200은 AWS 검증이 아니다.** 운영 CloudFront 배포 주소 등 실제 AWS 경로로 연결하되 Host·TLS·CloudFront 경로 정책을 유지하는 검증 방법을 선택한다. S3 화면 200만으로 DB 연결 정상이라고 판단하지 않는다.

자동 API POST·SQL CRUD는 본 런북의 기본 검증에 포함하지 않는다. 쓰기 테스트가 필요하면 업무 데이터와 분리된 승인된 절차를 사용한다.

### Step 8. 최초 DNS 백업 기반 AWS A·AAAA 복구

1. 해당 사고의 최초 DNS 백업에서 도메인·Hosted Zone·before 전체 객체를 확인한다.
2. 현재 A·AAAA를 다시 조회한다.
3. 이미 백업과 정확히 같으면 DNS 변경을 생략한다.
4. 예상한 Azure 전환 레코드인지 확인한다. 다른 작업자가 바꾼 레코드라면 중단하고 조정한다.
5. **현재 Azure A·AAAA의 정확한 객체를 DELETE하고, 백업의 AWS A·AAAA 객체를 CREATE하는 복구 배치**를 준비한다.
6. 삭제 대상·복구 대상·도메인·존을 검토한 뒤 승인한다.
7. 한 배치로 제출하고 변경 ID를 보관한다.
8. GetChange에서 INSYNC를 확인한다.

기존 백업은 CloudFront Alias A·AAAA였다. 예전 IP나 TTL만 추측해 넣지 않고 **이번 사고의 백업을 사용**한다. AliasTarget의 HostedZoneId와 운영 Hosted Zone ID를 혼동하지 않는다.

Route 53 DELETE는 기존 값과 정확히 일치해야 하며, ChangeBatch는 전체 성공 또는 전체 거부로 처리된다. [AWS 공식 문서](https://docs.aws.amazon.com/Route53/latest/APIReference/API_ChangeResourceRecordSets.html)

INSYNC 이후에도 사용자 DNS 캐시·브라우저 연결은 즉시 갱신되지 않을 수 있다. 공개 A·AAAA, AWS HTTPS·API를 확인한다. CloudFront 레코드의 응답 IP를 과거 특정 IP 하나로 고정해 비교하지 않는다.

Windows에서 Azure 확인을 위해 hosts 파일을 바꿨다면 `4.230.17.213 mission-critical.site` 같은 수동 항목을 제거하고 확인한다. hosts는 Route 53 변경으로 자동 복구되지 않는다.

### Step 9. 기록 보관·사고 잠금 해제·테스트 작업 정리

보관할 것:

- 최초 DNS 백업·복구 배치·변경 ID.
- DB 백업·양쪽 데이터 비교·시퀀스 변경·복제 확인 결과.
- VM `/var/lib/petclinic-db-dr/`의 해당 사고 기록과 오류 파일.
- 종료된 Managed Run Command의 실행 결과.

실행·원격 프로세스가 종료됐고 DB 원복이 검증된 뒤, 같은 사고의 잠금을 획득한 상태에서 `active-incident`를 보관·해제한다. **실행 중인 잠금 파일을 삭제해 잠금을 우회하지 않는다.** 실패 원인을 조사하기 전에 기록을 지우지 않는다.

Managed Run Command 정리 원칙:

- VM별 누적 작업 리소스 한도로 새 작업 등록이 실패한 이력이 있다. 테스트 후 누적을 정리한다.
- 해당 사고 이름의 리소스만 선택한다.
- Succeeded·Failed·TimedOut·Canceled 등 종료 상태를 확인한다.
- 결과를 접근 제한된 파일로 보관한 뒤 삭제한다.
- Running·Pending 작업, 다른 사고·팀원의 작업을 무차별 삭제하지 않는다.
- **이 프로젝트에서 VM이 중지되면 원격 작업 삭제가 거부됐다. 반드시 VM이 실행 중일 때 작업 정리를 끝낸다.**

이 단계는 디스크 이미지 삭제가 아니다. Docker 이미지 캐시를 prune하거나 정상 백업을 삭제하지 않는다. [Managed Run Command 공식 안내](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/run-command-managed)

### Step 10. Gateway 제거 후 VM 할당 해제

AWS DNS·서비스 복귀를 확인하고 Azure의 남은 사용자 요청 처리 정책을 결정한 뒤 정리한다. 이전 DNS 캐시로 Azure에 접속하는 사용자는 중단·유지보수 응답을 받을 수 있다. 이때 Azure 쓰기를 다시 열지 않는다.

삭제 대상은 `Pet-DR-appgw` 하나다. 보존 대상:

- `Pet-DR-appgw-pip` 고정 공인 IP.
- VM·OS/데이터 디스크·이미지 캐시.
- Azure PostgreSQL·Key Vault·인증서·관리 ID.
- VNet·서브넷·VPN 등 복제에 필요한 네트워크.

아래는 승인된 정리 시 운영자 PowerShell/CLI에서 사용할 수 있는 한 줄 명령이다. 전체 리소스 그룹 destroy를 사용하지 않는다.

```powershell
az network application-gateway delete --subscription b560586a-65a7-4ad6-9301-a7ae749b0155 -g FINAL -n Pet-DR-appgw
```

Gateway 삭제 완료와 원격 작업 정리 완료 후:

```powershell
az vm deallocate --subscription b560586a-65a7-4ad6-9301-a7ae749b0155 -g FINAL -n Pet-DR-vm
```

단순 OS shutdown보다 Azure의 **deallocated 상태**를 최종 기준으로 한다. VM을 삭제하거나 캐시 이미지를 지우는 작업은 아니다.

### Step 11. 최종 확인

- [ ] 해당 DR 및 별도 DB 실행 중 작업이 없음.
- [ ] Azure에서 추가한 업무 변경이 AWS에 보존됨.
- [ ] AWS 업무 계정 LOGIN·Proxy 연결 정상.
- [ ] Azure 구독 활성·복제 streaming·오류 증가 없음.
- [ ] DNS A·AAAA가 최초 AWS 백업과 일치.
- [ ] 실제 AWS 경로의 Web·API 응답 정상.
- [ ] Azure Web·WAS 중단, 부팅 시 자동 쓰기 재개 방지.
- [ ] 해당 사고의 active-incident 해제, 증거·백업 보관.
- [ ] 해당 사고의 종료된 Managed Run Command 정리.
- [ ] Gateway 없음, 고정 IP 보존.
- [ ] VM PowerState/deallocated.

## 5. 실패 시 멈추는 기준

| 실패 지점 | 유지할 상태·다음 조치 |
| --- | --- |
| 양쪽 데이터 불일치·충돌 | 양쪽 업무 쓰기 차단 유지, 데이터 복귀 계획 검토 |
| 시퀀스·슬롯·복제 오류 | AWS LOGIN 복구 보류, 임의 슬롯 진행·테이블 삭제 금지 |
| AWS WAS/API 장애 | DNS AWS 복귀 보류, 기존 Azure 쓰기를 임의 재개하지 않음 |
| DNS 결과 불명 | 같은 배치를 무조건 재제출하지 말고 변경 ID·현재 레코드 확인 |
| 원격 작업 정리 실패 | VM을 켜둔 채 상태 확인 후 재정리, 먼저 deallocate하지 않음 |
| 최종 확인 미완료 | 다음 DR 테스트 시작 보류 |

## 6. 다음 테스트 시작

완료 기준 충족 후에만 운영자 Lambda `petclinic-dr-failover-start`에서 새 실행을 시작한다.

```json
{
  "action": "dr_start",
  "dr_declared": true
}
```

이전 사고번호·실행 ARN·승인 해시를 재사용하지 않는다. 이전 SUCCEEDED·ABORTED 실행의 Redrive가 새 테스트 시작 방법은 아니다.

**환경 원복과 코드 원복은 다르다.** 정상 이미지 캐시·실패 로그·승인된 핫픽스를 무조건 이전 버전으로 되돌리지 않는다. 이번 서비스 검사 null 처리 핫픽스도 환경 복귀만을 이유로 삭제하지 않는다.

## 7. 과거 원복과 이번 원복의 구분

이전에 실제 수행한 원복은 양쪽 데이터가 같아 업무 행 복사가 필요 없었던 경로였다. DB 백업 → 필요 시 시퀀스 조정 → 복제 재개 → AWS LOGIN 복구 → 작업 정리 → Gateway 삭제 → VM 할당 해제 순서로 확인했다.

**Failover가 끝나 DNS가 Azure로 바뀌고 새 쓰기가 발생한 이번 상태는 다시 조사해야 한다.** 과거의 데이터 일치·DNS AWS 유지 결과를 이번 원복의 검증 결과로 재사용하지 않는다. 실제 실행 결과는 본문 절차와 구분해 아래에 기록한다.

## 8. 실제 수행 기록

대상 사고: `DR-367472f69ea0462bb99236901ccd`.

현재 기록 상태: **Failback 및 다음 테스트 전 대기 상태 복구 완료**. 아래는 이번 작업에서 실제 관측한 결과이며 향후 상태를 보장하는 값은 아니다.

| 항목 | 실제 확인 |
| --- | --- |
| Failover 실행 | SUCCEEDED, 진행 중 통합 실행 없음 |
| Azure 앱 | Web·WAS 중단 확인 |
| 데이터 | 9개 테이블의 건수·내용 해시 일치 |
| owners | 양쪽 30건, 데이터 삭제·복사 없음 |
| 시퀀스 | 양쪽 확인 결과 추가 보정 불필요 |
| AWS petclinic_app | 같은 역할 OID 16640, LOGIN 복구, 업무 연결 재개 |
| Azure 복제 | petclinic_sub 활성, petclinic_azure streaming, 워커 1개 |
| RDS Proxy | AVAILABLE |
| AWS 사전 검증 | DNS 전환 전 CloudFront에 직접 연결해 Web·API HTTP 200 |
| DNS | Azure A 삭제, 최초 CloudFront Alias A·AAAA 복구 |
| Route 53 변경 ID | /change/C02353963H559PFL8FHOW, INSYNC 확인 |
| 공개 서비스 | AWS 경로의 Web·API HTTP 200, API JSON 배열 6건 확인 |
| 사고 잠금 | DNS 복구 및 DB 재검증 후 active-incident 해제 |
| 원격 작업 | 이번 사고 9개 실행 결과 보관·리소스 삭제 완료, 최종 목록 0개 |
| Gateway | 삭제 완료, 최종 목록 0개 |
| 고정 공인 IP | 4.230.17.213, Static 보존 |
| VM | ProvisioningState/succeeded, PowerState/deallocated |
| 최종 서비스 재확인 | Gateway 삭제·VM 할당 해제 이후에도 AWS Web·API HTTP 200 |

VM에 보관한 백업·검증 기록:

- `/var/lib/petclinic-db-dr/rollback-20261214T050510Z/`: 양쪽 DB dump, 복구 전후 메타데이터.
- `/var/lib/petclinic-db-dr/failback-complete-20261214T050843Z/`: 사고 잠금 보관·최종 DB 검증.

로컬의 `.terraform/failback-dns-20261214T050519Z/`에는 이번 사고의 원본 DNS·복구 전 DNS·복구 배치·변경 ID를 보관했다. `.terraform/runcommand-failback-20261214T050934Z/`에는 원격 작업 9개 결과를 보관했다. 이 파일들은 Git 커밋 대상이 아니다.

환경 복구 과정에서 Terraform 전체 apply나 DB 클래스 변경을 실행하지 않았다. 서비스 검사의 Backend Health null 처리 핫픽스는 유지했다. 자동 Failback Lambda를 새로 만든 것은 아니다.
