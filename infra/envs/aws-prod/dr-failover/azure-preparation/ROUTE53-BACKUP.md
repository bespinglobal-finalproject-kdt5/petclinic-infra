# 하나의 시작 Lambda·통합 DR 그래프

아직 apply 전이다. 배포 후 us-east-1의 `petclinic-dr-failover-start` Lambda 한 개에서 시작과 모든 승인을 제출한다. 같은 이름의 Step Functions 한 실행에 DNS 결과부터 VM·Gateway·DB·앱 기동까지 표시한다.

## 1. 시작 이벤트

```json
{"action":"dr_start","dr_declared":true}
```

DNS A·AAAA 백업 성공 후 상태 머신을 시작한다. 백업 실패 시 VM·Gateway를 기동하지 않는다. 사고번호는 자동 생성하며 응답의 `execution_arn`을 이후 모든 승인에 사용한다. 응답 불명 시 실행 목록부터 확인하고 중복 시작하지 않는다.

백업 원본은 응답·상태 머신 시작 입력의 `dns_backup` 및 `/aws/lambda/petclinic-dr-failover-start` 로그의 `route53_records_backup`에 남는다. 로그는 30일 보존하며 S3 영구 저장·자동 DNS 복구 기능은 없다. 기존 공개 존 A·AAAA의 AliasTarget·TTL·ResourceRecords·라우팅 속성을 보존하고, AAAA가 없으면 없는 상태를 기록한다.

## 2. 같은 Lambda에서 단계별 승인

모든 이벤트 형식은 동일하고 action만 바꾼다. DB도 별도 실행 ARN이나 별도 승인 Lambda로 이동하지 않는다.

```json
{"action":"Route53BackupApproval","execution_arn":"처음 받은 통합 실행 ARN","decision":"ok"}
```

| 확인할 결과 상태 | 승인 action | 승인 후 작업 |
|---|---|---|
| Route53BackupResult의 dns_backup | Route53BackupApproval | VM 시작 |
| VmResult의 vm | VmApproval | Gateway 생성 |
| GatewayResult의 gateway.response | GatewayApproval | AWS RDS의 petclinic_app DB 계정 접근 차단 |
| AwsAzureDataResult의 comparison·aws_write_fence | AwsAzureDataApproval | 전환 직전 자동 검사·구독 중단·시퀀스 보정 |
| AwsDbBlockResult의 fence | AwsDbBlockApproval | AWS·Azure 데이터 조회·비교 |
| DbAppStartResult의 app_start·handoff_id | AzureAppStartApproval | Web·WAS 기동·API 읽기 확인 |

`inspect`는 결과 조회만, `ok`는 성공 신호로 다음 작업 진행, `no`는 실패 신호로 해당 승인 Task를 실패 종료한다. 각 대기는 최대 24시간이다. 다른 단계의 action으로 승인할 수 없다. 승인 대기는 Task 하나로 표현하며 별도 승인 Choice/Rejected 노드는 없다.

거부·시간 초과·실행 중단은 이미 시작된 VM·Gateway·DB 계정 차단·구독을 자동 복원하지 않는다. Gateway의 준비 결과 확인은 실제 홈페이지 응답 검사가 아니다.

## 3. 전체 흐름

```text
DR 시작 → DNS 백업 → Route53BackupApproval
  → VM 시작·Running 확인 → VmApproval
  → Gateway 생성·구성 확인 → GatewayApproval
  → petclinic_app DB 계정 신규 로그인 차단·기존 세션 종료·잔여 세션/미결 트랜잭션 확인
  → AwsDbBlockResult → AwsDbBlockApproval
  → AWS·Azure 데이터 조회·비교 → AwsAzureDataResult → AwsAzureDataApproval
  → 구독 중단·시퀀스 보정·DB 검증
  → AzureAppResult: DB 전환·앱 기동 준비 결과 표시 → AzureAppStartApproval
  → Web·WAS 기동·readiness·API 읽기 확인
  → [추가] Backend health·HTTPS·API 검증 → DNS 변경안 표시·사람 승인
  → Route 53 전환·INSYNC·외부 DNS/HTTPS 확인 → Done
```

`Done`은 DB·앱뿐 아니라 서비스 검증·승인된 DNS 전환·외부 DNS/HTTPS 확인까지 완료된 상태다. 자동 API 쓰기 테스트·자동 원복은 포함하지 않는다. 추가 DNS 승인 JSON과 PDF 대응은 [트래픽 전환 안내](../traffic-switch/README.md)를 따른다.

## 4. 구현·배포 범위

- [main.tf](./main.tf): 기존 VM·Gateway 로직, 승인, DNS 권한·패키지 검증 및 DB 상태 정의 연결.
- [activation_entry.py](./activation_entry.py): 시작·앞단 및 DB 승인 처리. DNS 구현은 [Route 53 백업 코드](../route53-backup/route53_backup.py)를 호출하며 SQL은 실행하지 않는다.
- [tools/build_activation_entry.py](./tools/build_activation_entry.py): 팀원 ZIP의 기존 파일 바이트를 보존하고 통합 진입 파일과 별도 Route 53 백업 파일을 추가해 새 ZIP을 생성한다.
- 기존 DB 모듈은 원본 실행 정의를 output으로 공개한다. 통합 그래프는 이름 접두사와 승인 연결만 조정해 재사용하며, DB Lambda·SQL·VM 작업 코드는 변경하지 않는다.

기존 독립 `petclinic-db-failover` 상태 머신은 보존하지만 직접 시작하지 않는다. 독립 승인 Lambda·전용 역할·정책·로그는 제거 대상이며 통합 흐름에서는 사용하지 않는다. 예전 DB 프로세스와 통합 실행을 동시에 시작하지 않는다. 시작 코드의 진행 중 실행 조회는 원자적 잠금이 아니며 DB의 기존 사고번호 잠금도 유지한다.

패키지 빌드 후 plan·검토·apply해야 콘솔에 반영된다. 현재 전체 plan에는 기존 orchestration 정리 등 다른 미적용 변경도 포함될 수 있으므로 전체 변경 목록을 별도로 검토한다.

## DB에서 사람이 확인하는 세 지점

| 대상 | 결과 표시 | 사람 승인 action |
|---|---|---|
| petclinic_app DB 계정 접근 차단 | AwsDbBlockResult | AwsDbBlockApproval |
| AWS·Azure 데이터 비교 | AwsAzureDataResult | AwsAzureDataApproval |
| DB 전환 완료·앱 기동 준비 | AzureAppResult | AzureAppStartApproval |


AWS 계정·IAM 사용자를 차단하는 것이 아니다. AWS RDS 안의 PostgreSQL 업무 계정 petclinic_app만 NOLOGIN으로 바꾸고 그 계정의 세션만 종료한다. 관리자 petclinic·복제 계정 petclinic_azure는 유지한다.

AzureDbCheck·DbWait·DbRestoreRequest는 원격 작업 완료를 재조회하는 자동 내부 단계다. 전환 직전 petclinic_app 차단 유지·Azure 복제 대상 준비 확인은 자동으로 유지하지만 DbPreflightApproval 사람 승인 단계는 없다. 기존 독립 DB 실행 경로는 호환성을 위해 그대로 보존한다.

DB 전환·검증 성공 후 AzureAppResult → DbAppStartApproval에서 사람 승인 → DbAppHandoff → 기존 DB 앱 기동 Lambda 순서로 진행한다. DB 인계 ID·구독 중단·워커 0 확인은 기존 앱 경로에서 유지한다.

계정 차단은 AwsDbAccount → AwsDbBlockCheck → AwsDbBlockResult → AwsDbBlockApproval, 데이터 비교는 AwsAzureDataDiff → AwsAzureDataCheck → AwsAzureDataResult → AwsAzureDataApproval 순서다. 별도 DbBuildPreflightRequest·preflight 원격 호출·완료 판단 노드는 제거했다. 차단 유지·복제 준비 상태 검사는 DB 전환 worker 내부에서 유지한다.
