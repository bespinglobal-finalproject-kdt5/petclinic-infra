<!-- [변경] : SG 조작 없이 전용 계정 NOLOGIN·세션 종료와 콘솔 승인 흐름을 사용한다. -->
# DB DR — AWS 콘솔에서 비교 확인·승인 후 같은 실행 계속

이 문서는 **callback 승인 방식으로 수정한 코드의 배포 이후** 절차다. 코드 수정만으로 현재 배포된 Lambda·상태 머신은 바뀌지 않는다. 기존에 완료한 DR 사고를 다시 실행하지 않는다.

## 전체 흐름

```text
Step Functions 콘솔: petclinic-dr-azure-activation에 incident_id 한 번 입력
→ 앞단 자동: Azure VM 시작·준비 확인·Gateway 준비 확인
→ 앞단 성공 시 StartDatabase: 같은 사고번호로 DB 상태 머신 자동 시작
→ DB 자동: VM 사고번호 잠금·선점 기록
→ AWS petclinic_app NOLOGIN 커밋 → 기존 일반 세션 종료 (Proxy 풀 포함)
→ 로그인 차단·세션 0·해당 계정 미결 트랜잭션 0 확인
→ 자동: 양쪽 DB 조회·테이블별 건수·일치 여부·불일치 목록 생성
→ ReviewComparison: 비교 요약 표시
→ WaitForManualComparison: 같은 실행이 RUNNING으로 대기
→ 담당자: 비교 요약 검토
→ 승인 전용 Lambda 콘솔: 테스트 버튼으로 approve 신호 제출
→ 같은 실행 재개 → 전환 직전 두 항목 조회
→ ReviewPreflight / WaitForPreflightApproval: AWS 업무 세션·Azure 복제 상태 표시
→ 담당자: 두 항목 확인 후 stage=preflight로 별도 승인
→ 승인 대기 중 변동 여부를 다시 확인
→ 자동: Azure 구독 DISABLE·워커 0·구독 중단 전후 대조·시퀀스 보정
→ 자동: 시퀀스 보정 이후 데이터 추가 대조·인계 ID 생성·검증 지표 기록
→ ReviewAppStart / WaitForAppStartApproval: DB 완료 결과 표시·앱 기동 승인 대기
→ 담당자: stage=app_start로 Web·WAS 기동 허락
→ 자동: DB 인계 재검증·Azure Web/WAS 기동·readiness·API 읽기
→ 같은 Step Functions 실행 SUCCEEDED
```

수동 작업은 데이터 비교, 전환 직전 상태, Web·WAS 기동 허락의 총 세 번이다. 데이터 조회는 자동이며 별도 SQL 실행·승인 JSON 파일·토큰/해시 복사·15분 만료 제한은 없다. 대기 중에는 Lambda를 계속 실행하거나 조회 루프를 돌리지 않는다. Standard 상태 머신의 서비스 최대 실행 기간은 적용되며 무한 보존을 보장하지 않는다. 개별 Lambda·Azure 원격 작업 제한도 유지한다.

**버튼은 Step Functions 화면의 사용자 정의 버튼이 아니다.** 대기와 비교 요약은 Step Functions, 승인 버튼은 별도 Lambda의 `테스트` 버튼이다. 새 cutover 실행을 시작하지 않는다. 이 버튼은 실제 DB 전환을 재개하는 운영 동작이다.

## 1. 시작 전 조건

- AWS 계정 723926525504, 리전 us-east-1(버지니아 북부)을 사용한다.
- DR 시작 전 일반 운영 apply·배포·자동 복구를 통제하고 복귀 검토 전까지 유지한다. Lambda 경로는 SG를 변경하지 않는다. 별도 수동 경로에서 차단한 SG는 일반 apply로 복원될 수 있다.
- EKS WAS·Proxy는 petclinic_app 계정을 사용해야 한다. 이 계정만 NOLOGIN·세션 종료로 차단한다. 다른 관리·배치 계정과 Azure 전환 전 쓰기 통제는 담당자의 외부 운영 전제다.
- Azure 이미지·DB와 필요한 Key Vault 인증정보를 미리 준비한다. VM 시작·Gateway 준비는 팀원 앞단 자동화가 수행한다. Azure 직접 업무 트래픽은 검증 전까지 차단한다.
- VM 관리 ID는 pg-admin-user/password 및 aws-pg-admin-user/password를 읽어야 한다. AWS 관리자 petclinic과 복제 연결 계정 petclinic_azure는 별개다. 복제 계정은 변경하지 않는다.
- 콘솔 사용자는 상태 머신 시작·실행 이력 조회 및 승인 Lambda InvokeFunction 권한이 필요하다. 승인 Lambda는 DB·SG·Azure 변경 권한이 없다.
- prepare부터 실제 AWS 업무 계정 NOLOGIN·기존 세션 종료가 발생한다. AWS 앱의 DB 접근이 중단되므로 조회 전용 테스트가 아니다. SG 백업·변경과 Azure 컨테이너 사전 중단은 하지 않는다.

## 2. 앞단 상태 머신만 한 번 시작

1. us-east-1 → Step Functions → **petclinic-dr-azure-activation** → 실행 시작.
2. 실제 신규 사고번호(영문·숫자·하이픈 1~40자)를 정하고 실행 이름은 `사고번호-activation`으로 입력한다. 진행 중/완료된 사고번호나 VM 기록을 임의로 재사용·삭제하지 않는다.
3. 아래 예시의 사고번호를 실제 신규 값으로 바꾼다. DB용 incident나 mode를 별도로 입력하지 않는다.

```json
{
  "incident_id": "DR-EXAMPLE-001"
}
```

앞단의 VM 준비·Gateway 준비가 모두 ready인 경우에만 StartDatabase가 실행된다. pending이면 앞단 조회를 기다리며 실패하면 DB는 시작하지 않는다. 팀원 Lambda의 코드·ZIP은 변경하지 않는다.

자동 전달되는 DB 입력은 `incident=앞단의 incident_id`, `mode=prepare`이며 DB 실행 이름은 `사고번호-db`다. 업무 계정은 Terraform의 `db_dr_source_workload_user`(기본·허용값 petclinic_app)로 전달한다. 관리자 petclinic은 차단 대상이 아니다. 복제 계정 petclinic_azure를 넣지 않는다.

**DB 상태 머신 petclinic-db-failover를 별도로 수동 시작하지 않는다.** 같은 사고번호의 실행 이름을 고정하므로 앞단을 다른 이름으로 재실행해도 기존 DB 실행을 새로 덮어쓰지 않는다. 중복 이름 충돌·응답 불명 시 새로운 이름으로 우회하지 않고 실행 이력을 조사한다.

StartDatabase는 DB 실행을 비동기로 접수하고 결과의 `database.ExecutionArn`에 DB 실행 ARN을 남긴다. 앞단의 SUCCEEDED는 **VM·Gateway 준비 및 DB 시작 접수 완료**이지 전체 DR 완료가 아니다. DB 실패가 이미 끝난 앞단의 상태를 나중에 바꾸지는 않는다.

앞단 실행의 StartDatabase 결과 또는 연결된 DB 실행 링크로 **petclinic-db-failover의 해당 자식 실행**을 연다. 비교 요약·승인·최종 결과는 그 DB 실행에서 확인한다. DB 입력에는 AWS_STEP_FUNCTIONS_STARTED_BY_EXECUTION_ID로 앞단 실행 ARN도 전달해 콘솔에서 연관 관계를 확인할 수 있다. 앞단의 1800초 제한은 DB 수동 비교 대기 시간에 적용되지 않는다.

`enable_db_dr_failover=false`이면 DB 자동 연결과 시작 권한을 추가하지 않고 기존 앞단 전용 동작을 유지한다. 이 값을 이미 배포한 DB 자원을 지우는 용도로 사용하지 말고 변경 계획의 삭제 대상을 확인한다.

## 3. AWS 콘솔에서 자동 비교 요약 확인

**연결된 DB 실행**의 Graph view에서 `ReviewComparison`을 선택해 **Output**을 확인하거나, `WaitForManualComparison`을 선택해 **Input**을 확인한다. prepare 완료 후에도 실행 상태는 SUCCEEDED가 아니라 **RUNNING**이다.

요약은 최상위 `comparison`에 있다. 웹 표가 아니라 콘솔 JSON 형태다.

```json
{
  "incident": "DR-실제-신규사고번호",
  "comparison": {
    "status": "MATCH",
    "different_tables": [],
    "tables": [
      {
        "table": "owners",
        "aws_count": 21,
        "azure_count": 21,
        "match": true
      }
    ]
  }
}
```

실제 요약은 owners, pets, roles, specialties, types, users, vet_specialties, vets, visits의 9개 테이블을 포함한다. 위 예시는 형식 안내다. 업무 행 원문·이름·전화번호·비밀번호는 요약에 넣지 않는다.

- `MATCH`: 조회된 9개 테이블의 건수·전체 행 해시가 일치한다는 뜻이다. 무손실·다른 AWS 쓰기 경로의 완전 차단까지 증명하지는 않는다.
- `MISMATCH`: `different_tables`와 테이블별 건수·match를 검토한다. 건수가 같아도 내용이 다르면 match=false다.
- `UNCONFIRMED`: 원본 조회 실패·비교 자료 누락 등이므로 성공으로 간주하지 않는다. 조회하지 못한 건수 또는 해당 테이블의 match는 null이다.
- 요약은 prepare 시점 자료다. 수동 보정한 경우 그 이후 실제 양쪽 데이터를 다시 확인해야 하며, 콘솔의 과거 요약이 자동 갱신됐다고 보지 않는다.

## 4. 승인 전용 Lambda의 테스트 버튼

1. **같은 대기 중 실행**의 실행 ARN을 복사한다. 상태 머신 ARN이 아니라 `...:execution:petclinic-db-failover:...` 형식이다.
2. us-east-1 → Lambda → `petclinic-db-failover-approval` → `테스트`.
3. 아래 테스트 이벤트를 만들고 실제 실행 ARN으로 바꾼다. 팀 전체에 공유하는 테스트 이벤트 대신 개인 이벤트를 사용한다.

```json
{
  "execution_arn": "arn:aws:states:us-east-1:723926525504:execution:petclinic-db-failover:실제-실행이름",
  "decision": "approve"
}
```

4. 비교를 마쳤으면 `테스트`를 한 번 누른다. 이 호출이 실제 승인 신호다. 별도 cutover 실행은 만들지 않는다.

승인 함수는 해당 상태 머신의 현재 대기 실행인지 확인하고, 실행 이력에서 callback 토큰을 찾아 SendTaskSuccess를 호출한다. 담당자는 토큰을 볼 필요가 없고 함수 응답에도 토큰을 출력하지 않는다. 승인은 상태 머신 이력과 Lambda 호출 기록으로 조사한다. 승인 결과의 decision_request_id는 Lambda 요청 ID이지 담당자 신원을 대신하는 전자서명은 아니다.

정상 응답의 `status=resume_requested`는 재개 요청 성공이지 전체 전환 완료가 아니다. 원래 Step Functions 실행으로 돌아가 진행을 확인한다. 같은 ARN으로 다시 승인하지 않는다.

확인만 하고 싶으면 `decision`을 `inspect`로 바꾼다. 요약을 반환하지만 실행을 재개하지 않는다. 거절하려면 `reject`로 바꾼다. 거절 시 같은 실행은 ComparisonRejected에서 실패 종료하며 구독을 자동 복원하지 않는다. 이 경로는 SG를 변경하지 않는다.

이미 종료된 실행, 다른 상태 머신/계정의 실행, 아직 비교 대기 단계가 아닌 실행, 이미 처리된 callback은 거부된다. 15분 안에 승인해야 하는 제한은 없지만 무기한 대기를 운영 약속으로 삼지는 않는다.

## 5. 이후 자동 전환과 결과

첫 승인 후 ComparisonDecision → BuildPreflightRequest → RunDbStep(preflight) → ReviewPreflight → WaitForPreflightApproval에서 다시 대기한다. 두 번째 승인 후 PreflightDecision → BuildCutoverRequest → RunDbStep(cutover) → ReviewAppStart → WaitForAppStartApproval에서 앱 기동 허락을 기다린다. 세 번째 승인 후 AppStartDecision → AppHandoff로 이어진다.

- 승인 후 동일 계정 OID·NOLOGIN·petclinic_app 일반 세션 0·해당 계정 미결 트랜잭션 0을 재검증한다. AWS 접근 실패나 차단 해제는 Azure 구독 변경 전에 중단한다.
- 수동 보정 후에는 현재 Azure 스냅샷을 기준으로 구독 중단·시퀀스 보정 과정의 무결성을 검사한다. 과거 prepare의 불일치 해시를 승인 필수 조건으로 재사용하지 않는다.
- 구독 중단 도중 데이터·복제 오류 통계가 변하거나 구독 중단·시퀀스 보정·데이터 대조·앱 기동이 실패하면 자동 중단한다.
- psql로 조사했다면 연결을 종료해 작업 충돌을 방지한다. 관리자 조사 연결을 강제 종료하지 않으며 petclinic_app 세션만 차단·검증한다.

최종 SUCCEEDED 후 실행 Output의 `evidence.remote`에서 아래 항목을 확인한다.

| 항목 | 기대값 |
| --- | --- |
| subscription_disabled | true |
| workers | 0 |
| sequence_corrected | true |
| verification.subscription_stop.status | PASSED |
| verification.after_sequence.status | PASSED |
| verification.automatic_crud_tested / verification.schema_checks_performed | false |
| was_ready / web_ready / api_read_tested | true |
| api_write_tested | false（자동 API 쓰기 검증 생략） |
| dns_changed | false |
| account_fence.status | ACCOUNT_FENCED |
| account_fence.login_disabled | true |
| account_fence.sessions / account_fence.prepared_transactions | 0 |

앱 기동 후 자동 API 쓰기 검증은 수행하지 않는다. 자동 DB 직접 SQL CRUD와 스키마·제약조건·시퀀스 권한 사전 검사는 수행하지 않는다. 시퀀스 보정·데이터 대조와 앱 readiness·API 조회는 유지한다.

담당자는 Azure 접속 경로의 화면에서 직접 데이터를 등록하고 목록·상세에 표시되는지 확인한다. 화면에서 등록한 데이터는 자동 삭제하지 않는다. 외부 Gateway·DNS·사용자 트래픽 전환은 별도다.

## 전환 직전 상태 확인·두 번째 승인

[변경] : Graph view의 ReviewPreflight Output 또는 WaitForPreflightApproval Input의 preflight를 확인한다. 두 항목만 포함한다.

1. aws: petclinic_app의 일반 세션·해당 계정의 미결 트랜잭션 0. 기존 NOLOGIN과 계정 신원 확인도 이 차단 확인에 포함한다. 관리자·복제 계정은 종료하지 않는다.
2. azure: petclinic_sub 활성 상태·publication 범위·9개 복제 테이블의 초기 동기화 완료(state=r).

preflight 조회 자체는 읽기 전용이다. 데이터 스냅샷을 생성하거나 구독 중단·시퀀스 변경·앱 기동을 하지 않는다. 확인 실패 시 자동 중단하고 승인 대기로 넘어가지 않는다. 계정 최초 차단은 앞선 prepare에서만 수행한다.

같은 승인 Lambda petclinic-db-failover-approval에 새 테스트 이벤트로 제출한다. 첫 번째 승인과 execution_arn은 같고 stage만 다르다.

```json
{
  "execution_arn": "현재 대기 중인 실행 ARN",
  "decision": "approve",
  "stage": "preflight"
}
```

첫 번째 데이터 비교 승인은 stage=comparison(생략 시 기본값)이다. 두 번째에는 stage=preflight가 필수다. 첫 번째 승인 요청을 재전송해 두 번째 단계를 승인할 수 없다. decision=inspect는 현재 단계·조회 결과를 반환하고 재개하지 않는다. reject는 현재 단계에서 실패 종료하며 LOGIN·구독을 자동 복원하지 않는다.

내부 preflight_id는 같은 사고의 조회 결과를 연결하는 값이며 상태 머신이 자동 전달한다. 사람이 복사하거나 입력하지 않는다. 추가 15분 만료는 없다. 승인 대기 중 상태가 변했을 수 있으므로 cutover 직전 같은 두 항목을 다시 확인한다. 재확인 실패 시 구독 변경 전에 중단한다. 기존 cutover 내부의 데이터 보존 검증과 앱 기동 직전 DB 인계 검사는 별개로 유지한다.

## DB 전환 완료 후 Web·WAS 기동 허락

[변경] : DB cutover 성공만으로 앱을 기동하지 않는다. Step Functions의 ReviewAppStart Output 또는 WaitForAppStartApproval Input에서 app_start를 확인한다. ready_for_app, subscription_disabled=true, workers=0, sequence_corrected=true 및 검증 보고서를 표시한다. was_started=false는 이 실행에서 아직 앱 기동 명령을 실행하지 않았다는 뜻이지, 외부에서 기동한 컨테이너가 없음을 조사한 결과는 아니다.

같은 petclinic-db-failover-approval Lambda 콘솔에서 다음 테스트 이벤트를 실행한다.

```json
{
  "execution_arn": "현재 대기 중인 실행 ARN",
  "decision": "approve",
  "stage": "app_start"
}
```

승인 이후 AppHandoff → RunDbStep(start_app)에서 기존 앱 담당 코드가 DB 인계 ID와 완료 기록을 확인하고 verify_db_handoff.py로 실제 구독 중단·워커 0 상태를 재검사한 뒤 기존 app-start 경로로 Web·WAS를 기동한다. 기존 readiness·API 읽기 확인은 유지하며 자동 API 쓰기 테스트는 하지 않는다.

첫 comparison·두 번째 preflight 승인 이벤트는 이 단계에 사용할 수 없다. decision=inspect는 현재 대기 결과만 보여주고 기동하지 않는다. stage=app_start와 reject를 제출하면 앱 기동 경로로 진행하지 않으며 이미 끝난 DB 전환·구독·AWS 계정을 자동 원복하지 않는다. 새로운 Lambda를 별도로 만들지 않고 기존 승인 함수를 재사용한다. 이 코드는 운영 미배포다.

CLI는 operator.py continue에 --stage app_start 또는 continue.ps1에 -Stage app_start를 사용한다. 결과는 app_start-decision.json으로 분리한다. 내부 handoff_id는 상태 머신이 자동 전달하므로 복사해 입력하지 않는다.

## CLI를 사용하는 경우의 대체 승인

새 cutover 실행을 시작하는 옛 continue 입력은 더 이상 사용하지 않는다. Python 도구도 대기 중인 같은 실행의 ARN을 받아 승인 Lambda를 호출한다.

```powershell
python 'C:\실제저장소\infra\envs\aws-prod\db-dr-failover\tools\operator.py' continue '실제-대기-실행-ARN' --profile my-prod-login
```

PowerShell 도구도 같은 동작이다. 둘 중 하나만 사용하며 콘솔 승인과 중복 제출하지 않는다.

```powershell
& 'C:\실제저장소\infra\envs\aws-prod\db-dr-failover\tools\continue.ps1' -ExecutionArn '실제-대기-실행-ARN' -Profile my-prod-login
```

CLI 두 번째 승인은 operator.py continue 실행에 --stage preflight를 붙이거나 continue.ps1에 -Stage preflight를 지정한다. 결과는 preflight-decision.json에 저장된다. 첫 번째 comparison-decision.json과 모두 결과 기록이지 수동 승인 파일이 아니다. 파일이 이미 있거나 제출 결과가 불명확하면 삭제 후 재제출하지 말고 실행 상태를 조사한다.

## 배포·기존 사고·실패·복귀

- 이번 변경은 새 승인 Lambda·전용 IAM 역할/정책·로그 그룹을 추가하고 기존 DB Lambda와 상태 머신 정의를 갱신한다. 앞단 상태 머신에는 StartDatabase를 연결하고 실행 역할에 해당 DB 상태 머신만 StartExecution할 수 있는 권한을 추가한다. DB·VPN·EKS·RDS Secret을 생성·변경하는 코드가 아니다. 실제 plan은 별도로 검토한다. 전체 모듈 참조는 validate로 검사하고 앞단 연결은 mock AWS provider 테스트로 검증한다. 운영 apply·실제 자식 실행은 로컬 테스트에 포함되지 않는다.
- 기존 실행은 시작 당시의 상태 머신 정의를 사용한다. 새 callback 흐름은 새 정의로 시작한 실행부터 적용된다. 이미 끝난 DR을 새 이름으로 다시 실행하지 않는다.
- 기존 VM prepare·active-incident 기록과 과거 실행에서 생성한 SG 백업을 삭제하지 않는다. 완료된 사고의 재사용·신규 사고 준비는 별도 복귀/재구축 절차다.
- 실패 시 구독·시퀀스 자동 롤백은 없다. 이 Lambda 경로는 SG를 변경하지 않는다. Step Functions 이력, Lambda 로그, Azure Run Command와 VM /var/lib/petclinic-db-dr/ 기록을 함께 조사한다.
- callback 승인에는 SendTaskSuccess가 필요하다. AWS가 해당 작업의 리소스별 권한 범위를 지원하지 않아 Resource=*를 사용하되 리전을 제한한다. 이력 조회 권한과 코드의 실행 ARN 검증은 이 상태 머신으로 제한한다.
- 상태 이력에는 민감한 callback 토큰이 포함된다. 대기 중 실행 이력 전체를 공개 문서·채팅에 공유하지 않는다. 콘솔의 비교 요약만 공유한다.
- 승인 함수에는 함수 URL·공개 API를 만들지 않는다. 콘솔/CLI의 인증된 InvokeFunction 호출만 사용한다.
- DR 중 일반 aws-prod apply·자동 배포를 통제한다. 외부에서 AWS 쓰기를 막은 설정이 apply로 풀리지 않도록 계획을 검토한다.
- Azure 쓰기 개시 후 AWS SG 복원·구독 ENABLE·DNS 복귀는 별도 Failback이다.

## 로컬 검증

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s infra/envs/aws-prod/db-dr-failover/tests -v
python3 infra/envs/aws-prod/db-dr-failover/tools/build.py
terraform -chdir=infra/envs/aws-prod validate
# 앞단 모듈을 별도의 backend 없는 테스트 환경에 초기화한 뒤 mock provider 테스트
# 테스트 원본: infra/envs/aws-prod/dr-activation/tests/db_handoff.tftest.hcl
```

로컬 검증·빌드는 승인 함수 호출·배포·DB 전환을 실행하지 않는다. PowerShell의 실제 Windows 실행과 Lambda/Step Functions callback 통합은 별도 검증 대상이다.


## 콘솔에서 계정 차단 확인

ReviewComparison Output의 aws_write_fence에서 role=petclinic_app, status=ACCOUNT_FENCED, login_disabled=true, sessions=0, prepared_transactions=0, sg_changed=false를 확인한 뒤 승인 Lambda를 실행한다. 계정 차단 자체는 원격 worker가 관리자 연결로 수행하며 승인 Lambda는 SQL·SG를 변경하지 않는다.

승인 거절·원격 실패 시 자동 LOGIN 원복은 없다. 기록은 /var/lib/petclinic-db-dr/<사고번호>-aws-account-before.json에 보존한다. 복귀는 데이터 정합성 확인 뒤 별도 수행하며 일반 Terraform apply만으로 역할을 LOGIN으로 되돌리지 않는다. 기존 SG 방식 사고 기록을 새 방식으로 재사용하지 않는다.


### 데이터 비교 요약 범위

[변경] : 콘솔의 comparison은 AWS·Azure 각각의 행 수, 테이블별 일치 여부, 불일치 테이블 목록 세 가지로 제한한다. status는 이 결과의 전체 요약(MATCH/MISMATCH/UNCONFIRMED)이다. SHA-256은 내부 내용 비교에만 사용하며 요약에 원문 해시는 표시하지 않는다. 건수가 같아도 내용이 다르면 불일치다. 조회 실패·누락은 match=null/UNCONFIRMED이며 일치로 간주하지 않는다.

계정 차단 결과는 ReviewComparison Output의 aws_write_fence에 별도로 표시한다. 원본·복제 메타데이터는 비교 요약에서 제외하지만 내부 진단·구독 상태·전환 무결성 검사에는 유지한다. 승인 대기 상태에는 원본 prepare 전체를 복사하지 않는다. 기존 실행 이력과 VM 진단 기록에는 내부 조회 증거가 남을 수 있다.


## 전환 검증을 Lambda 콘솔에서 확인

[변경] : 별도 화면을 만드는 대신 Lambda 콘솔 → 모니터링 → CloudWatch 로그에서 db_dr_verification JSON 이벤트를 확인한다. 함수는 petclinic-db-failover, 로그 그룹은 /aws/lambda/petclinic-db-failover다. incident로 해당 사고를 구분한다. Step Functions RunDbStep(cutover) Output의 evidence.remote.verification과 최종 앱 결과에도 같은 보고서가 포함된다.

```json
{
  "event": "db_dr_verification",
  "incident": "신규사고번호",
  "mode": "cutover",
  "status": "ok",
  "handoff_id": "자동 생성된 내부 인계 ID",
  "verification": {
    "subscription_stop": {
      "status": "PASSED",
      "workers_before": 1,
      "workers_after": 0,
      "subscription_disabled": true,
      "errors_before": {"apply_error_count": 2, "sync_error_count": 0},
      "errors_after": {"apply_error_count": 2, "sync_error_count": 0},
      "error_delta": {"apply_error_count": 0, "sync_error_count": 0},
      "error_stats_unchanged": true,
      "data_unchanged": true,
      "tables": [{"table": "owners", "before_count": 22, "after_count": 22, "match": true}],
      "different_tables": []
    },
    "after_sequence": {"status": "PASSED", "data_unchanged": true, "tables": [], "different_tables": []},
    "automatic_crud_tested": false,
    "schema_checks_performed": false
  }
}
```

위 숫자와 tables 목록은 형식 예시다. 실제 보고서는 9개 테이블을 두 대조 단계에 모두 포함한다. 오류 통계는 누적값이 0인지가 아니라 전후 변화 여부를 확인한다. 시퀀스 보정 후 내용이 달라지면 실패 처리하고 인계 ID를 생성하지 않는다. 실패·타임아웃 시 확보한 단계 지표는 FAILED/PENDING/NOT_RUN으로 구분한다. 원격 출력에 검증 보고서가 없으면 상세 지표를 확인했다고 간주하지 않는다.
