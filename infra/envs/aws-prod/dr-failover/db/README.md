# DB DR 작업 Lambda — 통합 실행 내부 처리

## 운영자 진입점

시작·결과 확인·승인은 **petclinic-dr-failover-start Lambda와 같은 이름의 통합 Step Functions**에서 진행한다. DB 작업 Lambda는 Step Functions가 자동 호출하며 운영자가 직접 테스트하지 않는다.

- [전체 구성](../README.md)
- [통합 콘솔 사용 안내](../azure-preparation/ROUTE53-BACKUP.md)
- [DB 승인 이벤트](./COMMANDS.md)
- [서비스 검증·DNS 승인/전환](../traffic-switch/README.md)

이전 독립 DB 승인 Lambda·전용 IAM 역할/정책·로그·승인 제출용 CLI/PowerShell 도구는 제거 대상이다. 로컬 코드 변경만으로 AWS에서 삭제되지는 않으며 plan 검토 후 apply가 필요하다.

기존 독립 petclinic-db-failover 상태 머신은 이번 정리에서 삭제하지 않고 보존한다. 통합 경로에서 호출하지 않으며 새 사고를 직접 시작하지 않는다. 진행 중인 옛 실행이 있으면 승인 함수를 삭제하기 전에 별도로 확인해야 한다. source workflow.json.tftpl은 통합 그래프 구성에 재사용하는 원본 정의이므로 유지한다.

## DB 처리 순서

```text
Gateway 승인
  → petclinic_app DB 계정 NOLOGIN 커밋·기존 세션 종료·세션/미결 트랜잭션 0 확인
  → AwsDbBlockResult → AwsDbBlockApproval
  → AWS·Azure 업무 테이블 9개 조회·건수/내용 비교
  → AwsAzureDataResult → AwsAzureDataApproval
  → DrDbRequest → AzureDbRun
      차단 유지·복제 준비 검사 → petclinic_sub DISABLE → 워커 0 확인
      → 중단 전후 데이터/복제 오류 비교 → 시퀀스 보정·추가 대조 → 인계 ID 생성
  → AzureAppResult → AzureAppStartApproval
  → 기존 Web·WAS 기동·인계 재검증·readiness·API 읽기
  → 서비스 검증·DNS 변경 승인·전환·외부 확인 (같은 통합 실행)
```

AWS IAM 사용자나 AWS 계정을 차단하는 것이 아니다. PostgreSQL의 업무 계정 petclinic_app만 차단하며 관리자 petclinic·복제 계정 petclinic_azure는 유지한다. 다른 쓰기 주체의 통제는 별도 운영 전제다. SG 규칙을 백업·제거하거나 전환 전에 Azure 컨테이너를 중단하지 않는다.

## 주요 파일

| 파일 | 역할 |
|---|---|
| main.tf·variables.tf·outputs.tf·versions.tf | 기존 DB Lambda·로그·권한·공유 실행 정의 연결 |
| src/lambda_function.py | Azure VM 원격 작업 제출·조회·증거 전달 |
| src/worker.py | DB 계정 차단·비교·구독 중단·시퀀스·인계 ID |
| src/app_worker.py | 승인된 DB 인계 후 기존 앱 기동 |
| src/verify_db_handoff.py | 앱 기동 직전 구독 중단·워커 0 재검증 |
| src/probe.py·patch_start_dr.py | 조회 공통 함수·기존 앱 기동 코드 연결 |
| workflow.json.tftpl | 통합 상태 정의가 재사용하는 DB 원본 상태 정의 |
| tools/build.py | 배포 패키지·소스 해시 생성 |
| tools/configure_run_command_access.py | Azure Run Command 권한 조회·필요 시 별도 설정 |

원본 RDS 호스트는 Terraform 리소스 출력에서 전달한다. 비밀번호는 입력 JSON·저장소·결과 로그에 넣지 않는다. VM 관리 ID와 DR 앱의 Key Vault·Run Command 접근은 별도로 준비한다. WAS는 Proxy + petclinic_app + IAM 인증 배포가 완료되어 있어야 한다.

## 검증 결과

- 계정 차단: 로그인 불가·잔여 세션 0·해당 계정 미결 트랜잭션 0.
- 데이터 비교: 기존 9개 테이블의 양쪽 건수·일치 여부·불일치 목록. 해시는 내부 비교용이며 업무 행 원문은 콘솔 요약에 넣지 않는다.
- 구독 중단: verification.subscription_stop에 전후 워커 수·데이터·apply_error_count/sync_error_count 변화 기록.
- 시퀀스 보정 후: verification.after_sequence에 데이터 보존 결과 기록.
- DB 인계 ID는 cutover의 handoff_id, 앱 완료의 db_handoff_id로 이어진다.
- 검증 보고서는 Step Functions 출력과 event=db_dr_verification 로그에서 확인한다.

자동 SQL CRUD·API POST 테스트는 하지 않는다. 화면에서의 별도 수동 쓰기 확인은 DNS 전환 필수 조건으로 요구하지 않는다. 실패·no·실행 중단은 LOGIN·구독·컨테이너·DNS를 자동 원복하지 않는다. 단일 쓰기 대상·데이터 정합성 검토 후 별도 Failback을 수행한다.

## 배포 담당자

저장소 루트에서:

```bash
python3 infra/envs/aws-prod/dr-failover/db/tools/build.py
python3 infra/envs/aws-prod/dr-failover/azure-preparation/tools/build_activation_entry.py
```

그 뒤 aws-prod 루트에서 validate·plan을 검토한다. 소스와 ZIP 해시가 다르면 precondition이 배포를 막는다. apply는 DR 실행이 아니며, 일반 운영 apply·배포와 실제 DR 전환은 구분한다. 전체 plan에는 이전 orchestration 정리와 독립 승인 리소스 삭제도 포함된다.
