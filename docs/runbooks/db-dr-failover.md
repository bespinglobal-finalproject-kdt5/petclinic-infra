# AWS → Azure DB DR 실행 경로

이 문서는 저장소에서 실제 제공하는 실행 파일을 안내한다. Terraform으로 자동화 자원을 배포하는 작업과 실행 중 DB·컨테이너를 전환하는 작업은 별개다. 문서를 수정하거나 Terraform을 apply해도 DB 전환이 자동 시작되지는 않는다.

기존 수동 SQL 초안이 참조하던 독립 SQL 파일은 제공하지 않는다. 해당 초안의 psql 실행·시퀀스 계획 생성 순서는 사용하지 않고, 아래에서 목적에 맞는 **하나의 실행 경로**를 선택한다. 두 경로는 승인·보고서·잠금 방식이 다르므로 같은 사고에서 혼용하지 않는다.

## 실행 경로 선택

| 경로 | 제공하는 작업 | 포함하지 않는 작업 | 상세 절차 |
| --- | --- | --- | --- |
| 네 단계 통제 리허설 | AWS EKS의 WAS·Proxy DB 진입 차단, 기존 업무 세션 종료, 9개 업무 테이블 대조, Azure 구독 중단·워커 0 확인, WAS 기동·명시적 음수 ID SQL CRUD | 시퀀스 검사·보정, 자동 ID 발급 검증, DNS 전환, AWS 접근 불가 시 강제 전환 | [네 단계 실행 안내](../../scripts/db-dr/FOUR_STEPS.md) |
| Lambda·Step Functions | 앞단 VM·Gateway 준비 → 같은 사고번호로 DB 자동 잠금·조회·비교 요약 → 콘솔 검토·승인 Lambda → 같은 실행의 자동 cutover 구독 중단·시퀀스 보정·DB 검증 → app-start·API 조회 확인 | 자동 API 쓰기 검증, DNS 전환, 역복제·Failback | [배포 준비](../../infra/envs/aws-prod/dr-failover/db/README.md) · [실행·승인·실패 조사](../../infra/envs/aws-prod/dr-failover/db/COMMANDS.md) |

두 경로 모두 실제 운영 전환 성공을 검증한 것으로 간주하지 않는다. 특히 **네 단계 리허설의 CRUD 성공은 자동 ID를 사용하는 신규 업무 쓰기 개방 승인이 아니다.** 시퀀스 정합성을 따로 검토하지 않은 채 트래픽을 전환하지 않는다.

## 네 단계 리허설 — AWS RDS와 VPN에 접근 가능한 경우

### 1. 변경 전에 준비·조회

담당자는 [Terraform 출력 준비·인증·네트워크 전제](../../scripts/db-dr/FOUR_STEPS.md)를 먼저 확인한다.

- 공유 서비스 state에 현재 `db_dr_network` 출력이 반영되어 있어야 한다. RDS·EKS·Proxy SG ID를 수동으로 복사하지 않는다.
- AWS SQL은 로컬 SSH → 기존 Azure VM → VPN → AWS RDS 경로를 사용한다. AWS 관리 EC2·SSM에 SQL 파일을 전달하는 절차가 아니다.
- Azure SQL·Docker 작업은 기존 Azure VM Run Command로 전달한다. 실제 SQL은 [remote.py](../../scripts/db-dr/remote.py)와 [_step_remote.py](../../scripts/db-dr/_step_remote.py)에 포함되어 있어 별도 SQL 파일 설치가 필요 없다.
- AWS 관리자 인증, SSH 키·검증된 known_hosts, Azure 로그인·VM 관리 ID의 Key Vault 접근을 준비한다. 비밀번호를 명령행·보고서·저장소에 넣지 않는다.
- Azure VM·이미지를 준비하고 Azure 업무 트래픽은 차단한다. EKS의 WAS 외 관리·빌드·배치의 업무 쓰기 중단, 자동 복구·재배포 억제는 각 담당자가 인계한다.

저장소 루트에서 현재 프로필과 SSH 경로를 지정하여 **조회만** 실행한다.

```bash
DR_PROFILE=petclinic-tf
DR_SSH_KEY=/실제/SSH/키/경로
DR_SSH_HOSTS=/실제/검증된/known_hosts

python3 scripts/db-dr/aws_write_fence.py --check --incident DR-CHECK-001 \
  --profile "$DR_PROFILE" --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
python3 scripts/db-dr/compare_replication.py --check --incident DR-CHECK-001 \
  --profile "$DR_PROFILE" --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
```

`--check` 보고서는 `OBSERVED_ONLY`다. 업무 데이터 해시 불일치, 접속·권한·SG 출력 오류가 있으면 차단 작업 전에 해결한다. 테이블 수나 streaming 상태만으로 무손실을 선언하지 않는다.

### 2. 승인된 리허설에서만 ① → ④ 실행

구체적인 옵션·명령은 [네 단계 실행 안내의 승인된 통제 리허설](../../scripts/db-dr/FOUR_STEPS.md#승인된-통제-리허설-실행)을 따른다. 같은 사고번호·보고서 폴더·AWS 프로필·Terraform 루트를 사용한다.

| 순서 | 실제 실행 파일 | 다음 단계 전 확인 |
| --- | --- | --- |
| ① | [aws_write_fence.py](../../scripts/db-dr/aws_write_fence.py) | EKS·Proxy 진입 규칙 백업·제거, 기존 업무 연결 종료 확인. 나머지 쓰기 중단 인계는 `--writers-stopped`로 명시 |
| ② | [compare_replication.py](../../scripts/db-dr/compare_replication.py) | 차단 유지·잔여 세션·prepared transaction 확인, AWS→Azure→AWS 데이터 해시·건수 대조 |
| ③ | [disable_subscription.py](../../scripts/db-dr/disable_subscription.py) | ② 성공 보고서와 현재 데이터 재대조, Azure Web/WAS 중단, 구독 비활성·워커 0 확인 |
| ④ | [verify_azure_write.py](../../scripts/db-dr/verify_azure_write.py) | ③ 성공 보고서·AWS 차단 유지 확인, 기존 Compose 기동·readiness·음수 ID SQL CRUD·테스트 행 삭제 확인 |

① 이후에는 이미 AWS 업무 경로가 차단된다. 실패 시 다음 단계로 진행하거나 동일 작업을 재제출하지 않는다. 이 경로에는 시퀀스 보정 계획 생성 단계가 없으며, 과거 초안의 수동 SQL 단계를 끼워 넣지 않는다.

## Lambda 경로를 사용하는 경우

[변경]: 운영자 시작·승인은 petclinic-dr-failover-start Lambda 한 곳에서 처리한다. 같은 이름의 통합 Step Functions 실행 ARN을 끝까지 사용하며 별도 DB 실행·독립 승인 Lambda는 사용하지 않는다.

```text
DR 시작·DNS 백업 승인 → VM 승인 → Gateway 승인
  → petclinic_app DB 계정 접근 차단·결과 확인 → AwsDbBlockApproval
  → AWS·Azure 데이터 비교·결과 확인 → AwsAzureDataApproval
  → DB 전환 내부 상태 검사·구독 중단·워커 0·시퀀스 보정·데이터 검증
  → AzureAppResult → AzureAppStartApproval
  → Web·WAS 기동·readiness·API 읽기
  → Gateway Backend health·HTTPS·API 조회 검증
  → DNS 변경안 확인·Route53TrafficApproval → DNS 전환·외부 확인
```

승인 JSON은 [DB 콘솔 안내](../../infra/envs/aws-prod/dr-failover/db/COMMANDS.md), 전체 절차는 [통합 안내](../../infra/envs/aws-prod/dr-failover/azure-preparation/ROUTE53-BACKUP.md), DNS 전환은 [트래픽 안내](../../infra/envs/aws-prod/dr-failover/traffic-switch/README.md)를 따른다. decision은 ok/no/inspect이며 현재 실행의 단계별 action을 사용한다. 별도 preflight 사람 승인·수동 callback 토큰 입력은 없다.

통합 Lambda 경로는 SG를 변경하거나 Azure 앱을 사전 중단하지 않는다. NOLOGIN은 AWS IAM 계정이 아니라 RDS PostgreSQL의 petclinic_app DB 계정에 적용하며 관리자 petclinic·복제 계정 petclinic_azure는 유지한다. 다른 쓰기 주체의 통제는 별도 운영 전제다.

구독 중단·시퀀스 보정·추가 데이터 대조는 [worker.py](../../infra/envs/aws-prod/dr-failover/db/src/worker.py), 인계 재검증·앱 기동은 DB 앱 코드가 처리한다. 자동 SQL CRUD·API POST 테스트는 하지 않는다. 별도 수동 화면 등록 확인을 DNS 전환의 필수 조건으로 요구하지 않는다. verification 보고서는 Step Functions 결과와 db_dr_verification 로그에 남는다.

기존 독립 DB 상태 머신은 보존하되 새 사고를 직접 시작하지 않는다. 전용 승인 함수·역할·정책·로그는 제거 대상이다. 배포 plan 성공·코드 반영을 실제 DR 전환 성공으로 보고하지 않는다. apply와 DR 실행은 별도이며, 일반 운영 apply·배포·자동 복구는 DR 중 통제한다.

## AWS 접근 불가·실패·복귀

- 네 단계 리허설은 AWS RDS·제어 API·VPN에 접근할 수 있어야 한다. 접근 불가 시 검사 우회나 시간 초과만으로 Azure 업무 쓰기를 개방하지 않는다. 최종 대조 불가·손실 범위·AWS 재쓰기 위험을 담당자가 별도 판단한다.
- 네 단계의 보고서·`.started`·네트워크 백업을 보존한다. 부분 실패 후 잠금/기록 삭제·무조건 재실행을 하지 않고 [실패·복원 절차](../../scripts/db-dr/FOUR_STEPS.md#실패복원)로 조사한다.
- Lambda 경로는 해당 상태 머신 이력과 Azure VM 실행 기록으로 조사한다. 네 단계 보고서로 Lambda 승인을 대신하지 않는다.
- Azure가 쓰기 원본이 된 후 구독 재활성·AWS SG 복원·DNS 복귀는 별도 Failback 작업이다. 일반 Terraform apply로 차단 규칙을 되살리지 않도록 운영 배포도 통제한다.


## Lambda 경로의 앱 기동 승인

DB 완료 결과는 AzureAppResult에서 확인하고 같은 시작 Lambda에 action=AzureAppStartApproval, decision=ok를 제출한다. 앱 기동 전 DB 인계 ID·실제 구독 중단·워커 0을 재검증한다. 계정 차단·데이터 비교·앱 기동 승인 신호는 서로 재사용할 수 없다.
