# AWS → Azure DB DR 실행 경로

이 문서는 저장소에서 실제 제공하는 실행 파일을 안내한다. Terraform으로 자동화 자원을 배포하는 작업과 실행 중 DB·컨테이너를 전환하는 작업은 별개다. 문서를 수정하거나 Terraform을 apply해도 DB 전환이 자동 시작되지는 않는다.

기존 수동 SQL 초안이 참조하던 독립 SQL 파일은 제공하지 않는다. 해당 초안의 psql 실행·시퀀스 계획 생성 순서는 사용하지 않고, 아래에서 목적에 맞는 **하나의 실행 경로**를 선택한다. 두 경로는 승인·보고서·잠금 방식이 다르므로 같은 사고에서 혼용하지 않는다.

## 실행 경로 선택

| 경로 | 제공하는 작업 | 포함하지 않는 작업 | 상세 절차 |
| --- | --- | --- | --- |
| 네 단계 통제 리허설 | AWS EKS의 WAS·Proxy DB 진입 차단, 기존 업무 세션 종료, 9개 업무 테이블 대조, Azure 구독 중단·워커 0 확인, WAS 기동·명시적 음수 ID SQL CRUD | 시퀀스 검사·보정, 자동 ID 발급 검증, DNS 전환, AWS 접근 불가 시 강제 전환 | [네 단계 실행 안내](../../scripts/db-dr/FOUR_STEPS.md) |
| Lambda·Step Functions | 앞단 VM·Gateway 준비 → 같은 사고번호로 DB 자동 잠금·조회·비교 요약 → 콘솔 검토·승인 Lambda → 같은 실행의 자동 cutover 구독 중단·시퀀스 보정·DB 검증 → app-start·API 조회 확인 | 자동 API 쓰기 검증, DNS 전환, 역복제·Failback | [배포 준비](../../infra/envs/aws-prod/db-dr-failover/README.md) · [실행·승인·실패 조사](../../infra/envs/aws-prod/db-dr-failover/COMMANDS.md) |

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

전체 시작점은 **petclinic-dr-azure-activation**이다. 담당자는 incident_id를 한 번 입력하고 VM·Gateway ready 이후에만 DB 상태 머신이 자동 시작된다. DB에는 같은 값이 incident로 전달되며 mode: prepare도 코드가 지정한다. petclinic-db-failover를 별도로 수동 시작하지 않는다. 앞단은 DB 시작 접수 후 종료하므로 전체 DR 완료 여부는 연결된 DB 실행에서 확인한다.

양쪽 DB 조회와 건수·일치 여부·불일치 목록 생성은 자동이다. 해시는 내부 내용 비교용이며 콘솔 비교 요약에는 표시하지 않는다. 수동 작업은 Step Functions의 `ReviewComparison` Output/`WaitForManualComparison` Input 검토 후 승인 전용 Lambda의 테스트 버튼을 누르는 것이다. 같은 실행이 callback 신호를 기다리며 데이터 비교 승인 후 전환 직전 조회(preflight)를 수행한다. ReviewPreflight에서 AWS 업무 세션·미결 트랜잭션과 Azure 구독·복제 테이블 상태 두 항목을 확인하고 같은 승인 Lambda에 stage=preflight로 한 번 더 승인해야 구독 중단·시퀀스 보정으로 진행한다. 첫 번째 승인 재전송으로 두 번째 단계를 통과할 수 없다. 승인 JSON·수동 토큰/해시 입력·15분 만료는 사용하지 않는다. 이후 Azure 구독 상태와 전환 중 Azure 데이터 무결성을 검사한다. Lambda 경로는 SG 백업·규칙 제거·Azure 앱 사전 중단을 하지 않는다. 대신 prepare에서 petclinic_app NOLOGIN을 커밋하고 Proxy 풀을 포함한 기존 일반 세션을 종료한다. 로그인 차단·세션 0·해당 계정 미결 트랜잭션 0을 확인해 콘솔에 표시하고 승인 후 동일 계정·차단 상태를 재검증한다. 관리자·복제 계정과 다른 쓰기 주체는 차단하지 않는다. AWS 접근 불가나 차단 미확인 시 Azure 전환 전에 중단한다. 기존 prepare 이후 보정된 데이터도 현재 스냅샷을 기준으로 처리한다. 새 코드 배포 전에는 기존 Lambda의 제한이 그대로 남아 있으므로 실행 명령을 혼용하지 않는다.

시퀀스 보정·보정 후 데이터 대조·인계 ID 생성을 포함하는 구현은 [worker.py](../../infra/envs/aws-prod/db-dr-failover/src/worker.py)에 있으며 독립 SQL 파일로 실행하지 않는다. [COMMANDS.md](../../infra/envs/aws-prod/db-dr-failover/COMMANDS.md)의 배포 준비·prepare·콘솔 비교 요약 검토·승인 Lambda 호출·같은 실행의 자동 전환·결과 확인 순서를 사용한다.

Lambda 경로는 앱 기동 후 readiness·API 조회를 확인하며 자동 API 쓰기 검증은 수행하지 않는다. Lambda 경로의 자동 DB 직접 SQL CRUD와 스키마·제약조건·시퀀스 권한 사전 검사는 제거했다. 구독 중단 전후 및 시퀀스 보정 이후의 데이터 대조는 유지하고 결과를 verification에 기록한다. 해당 보고서는 Step Functions 결과와 Lambda의 db_dr_verification CloudWatch 로그에서 확인한다. 별도 네 단계 수동 경로는 변경하지 않았다. 담당자는 Azure 접속 경로의 화면에서 직접 데이터를 등록하고 목록·상세에 표시되는지 확인한다. 화면에서 등록한 데이터는 자동 삭제하지 않는다. 외부 Gateway HTTPS·DNS·사용자 트래픽 전환은 별도다.

`prepare`는 사고번호 선점 기록과 업무 계정 NOLOGIN·세션 종료·비교용 조회를 수행한다. SG 조작·Azure 앱 사전 중단은 하지 않는다. 실패·거절 시 자동 LOGIN 복구는 없으며 원래 역할 상태를 사고번호별 기록에 보존한다. cutover는 승인 후 구독·시퀀스·DB를 변경한다. 별도의 네 단계 수동 스크립트는 이번 변경 대상이 아니며 기존 SG·세션 차단을 유지한다. 배포 plan 성공이나 Lambda 배포 완료를 실제 DB 전환 성공으로 보고하지 않는다. Azure 앱의 Run Command 권한·VM의 원본 DB 인증 등 남은 실행 조건은 [배포 문서](../../infra/envs/aws-prod/db-dr-failover/README.md)에서 확인한다.

## AWS 접근 불가·실패·복귀

- 네 단계 리허설은 AWS RDS·제어 API·VPN에 접근할 수 있어야 한다. 접근 불가 시 검사 우회나 시간 초과만으로 Azure 업무 쓰기를 개방하지 않는다. 최종 대조 불가·손실 범위·AWS 재쓰기 위험을 담당자가 별도 판단한다.
- 네 단계의 보고서·`.started`·네트워크 백업을 보존한다. 부분 실패 후 잠금/기록 삭제·무조건 재실행을 하지 않고 [실패·복원 절차](../../scripts/db-dr/FOUR_STEPS.md#실패복원)로 조사한다.
- Lambda 경로는 해당 상태 머신 이력과 Azure VM 실행 기록으로 조사한다. 네 단계 보고서로 Lambda 승인을 대신하지 않는다.
- Azure가 쓰기 원본이 된 후 구독 재활성·AWS SG 복원·DNS 복귀는 별도 Failback 작업이다. 일반 Terraform apply로 차단 규칙을 되살리지 않도록 운영 배포도 통제한다.


## Lambda 경로의 앱 기동 승인 추가

[변경] : DB 전환 완료 뒤 ReviewAppStart에서 인계 상태·검증 보고서를 확인하고 WaitForAppStartApproval에서 대기한다. 담당자가 기존 승인 Lambda petclinic-db-failover-approval에 같은 실행 ARN, decision=approve, stage=app_start를 제출해야 Web·WAS를 자동 기동한다. 승인 후 인계 ID·실제 구독 중단·워커 0을 재검증하고 기존 app-start와 readiness·API 조회를 수행한다. 데이터 비교·전환 직전·앱 기동의 세 승인은 서로 재사용할 수 없다. 앱 기동 거절 시 이미 전환한 DB·계정을 자동 원복하지 않는다. 새 코드는 운영 미배포다.
