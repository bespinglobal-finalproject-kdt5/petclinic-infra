<!-- [변경] : SG 조작 대신 petclinic_app 계정 차단을 구현한 로컬 코드이며 운영 미배포다. -->
# PostgreSQL DB DR 자동화

기존 AWS RDS PostgreSQL → Azure PostgreSQL 전환용이다. DynamoDB·새 업무 테이블은 만들지 않는다. 루트 `../db-dr-failover.tf`가 버지니아 provider를 연결하며 기본 활성화 값은 true다. 배포와 DR 실행은 별개다.

## 남긴 파일

- `main.tf`, `approval.tf`, `variables.tf`, `outputs.tf`, `versions.tf`: Lambda·IAM·상태 머신·로그 관리
- `workflow.json.tftpl`: DB 완료 증거를 컨테이너 담당 단계로 전달
- `src/`: 실제 Lambda·DB·컨테이너·기동 패치 코드
- `src/approval.py`: 실행 이력에서 현재 callback 토큰을 찾아 같은 실행을 승인·거절
- `tools/build.py`: 기존 DR SDK와 소스를 ZIP으로 패키징
- `tools/operator.py`: 사고번호별 실행·수동 비교 완료 신호 제출
- `tools/continue.ps1`: PowerShell에서 승인 Lambda 호출·결과 자동 저장
- `tools/configure_run_command_access.py`: Azure 앱에 VM 한정 Run Command 역할 설정·조회
- `dist/db-failover.zip`, `dist/build-manifest.json`: 배포 산출물, Git 제외
- [COMMANDS.md](COMMANDS.md): 운영 실행·승인·장애 조사 명령

`tests/test_manual_flow.py`와 `tests/test_console_approval.py`는 클라우드·DB 변경 없이 수동 비교 신호와 전환 중단 조건을 검증한다. 배포 ZIP에는 테스트를 포함하지 않는다.

## 실행 계약

앞단 petclinic-dr-azure-activation의 VM·Gateway 준비 → 같은 incident_id를 incident로 전달해 DB prepare 자동 시작 → 양쪽 DB 조회 → AWS 콘솔의 테이블별 비교 요약 검토 → 첫 비교 승인 → 전환 직전 AWS 세션·Azure 복제 상태 조회 → 별도 상태 승인 → 같은 실행의 자동 구독 중단·시퀀스·DB 검증 → 별도 앱 기동 승인 → Web/WAS 기동·API 조회 확인 순서다. `ReviewComparison` Output 또는 `WaitForManualComparison` Input에서 9개 테이블의 양쪽 건수·일치 여부·불일치 목록을 확인한다. 개인정보·비밀번호는 비교 요약에 포함하지 않는다.

승인 버튼은 Step Functions 화면의 사용자 정의 버튼이 아니라 `petclinic-db-failover-approval` Lambda 콘솔의 테스트 버튼이다. 이 함수는 현재 대기 실행을 검증하고 callback을 전달한다. 새 cutover 실행·승인 파일 편집·토큰 복사·15분 제한은 없다. 내부 토큰·중복 방지 해시·인계 ID 검증은 유지하며 Standard 서비스 최대 실행 기간은 적용된다.

prepare가 오래됐거나 그 뒤 수동 보정해도 기존 기록을 보존하고 현재 Azure 스냅샷으로 전환 중 무결성을 검사한다. 과거 비교 요약이 자동 갱신되지는 않으므로 수동 보정 후 실제 데이터를 다시 확인한다. SG 백업·조회·규칙 제거와 Azure 앱 사전 중단은 하지 않는다. prepare에서 관리자 petclinic 연결로 전용 계정 petclinic_app의 NOLOGIN을 커밋한 뒤 IP 필터 없이 기존 일반 세션을 종료해 Proxy 풀 연결도 포함한다. 로그인 차단·세션 0·해당 계정의 미결 트랜잭션 0을 확인하고 비교 요약에 표시한다. 승인 후에는 같은 사고번호·동일 계정 OID와 차단 상태를 읽기 전용 재검증하며, 확인 실패 시 Azure 구독 변경 전에 중단한다. petclinic·petclinic_azure와 다른 쓰기 주체는 차단하지 않는다. Azure 전환 전 쓰기 통제와 다른 AWS 계정 통제는 운영 전제다. 원본 조회 실패는 비교 요약의 UNCONFIRMED로 표시하고 담당자가 판단한다. Azure 구독·전환 중 데이터 검증은 유지한다. 자동 API 쓰기 검증은 수행하지 않는다. 담당자가 Azure 접속 경로의 화면에서 직접 데이터를 등록하고 표시 여부를 확인한다. 자동 DB 직접 SQL CRUD와 스키마·제약조건·시퀀스 권한 사전 검사는 제거했다. 시퀀스 보정 SQL 자체의 오류와 보정 이후 데이터 보존은 계속 확인한다. 외부 Gateway·브라우저·DNS·트래픽 전환은 별도다.

실제 콘솔 조작·inspect/approve/reject 테스트 이벤트·CLI 대체 방법은 [COMMANDS.md](COMMANDS.md)를 따른다. 기존 완료된 실행을 다시 시작하거나 현재 운영에 새 코드를 자동 적용하지 않는다.

## 앞단 자동 연결

담당자는 petclinic-dr-azure-activation에 `incident_id`를 처음 한 번만 입력한다. Gateway가 ready인 성공 경로에서만 StartDatabase가 DB 상태 머신을 `사고번호-db` 이름으로 시작한다. DB에 별도로 mode: prepare를 입력하는 수동 시작은 불필요하다. 앞단 Lambda ZIP은 그대로 사용하고 상태 머신 정의와 한정된 StartExecution 권한만 연결한다.

앞단은 DB 시작 접수 후 종료한다. 앞단 SUCCEEDED를 전체 DR 성공으로 보지 않고 출력의 database.ExecutionArn/연결된 DB 실행에서 비교 대기·승인·전환 결과를 확인한다. DB 승인 대기를 앞단 30분 제한과 분리하기 위한 비동기 연결이다. 업무 계정은 루트 db_dr_source_workload_user(기본·허용값 petclinic_app)를 사용한다. enable_db_dr_failover=false이면 기존 앞단 전용 동작을 유지한다.

## 배포 준비

인프라 저장소 루트에서 빌드한다.

```bash
python3 infra/envs/aws-prod/db-dr-failover/tools/build.py
terraform fmt -check -recursive infra
terraform -chdir=infra/envs/aws-prod validate
```

소스와 ZIP의 해시가 다르면 Terraform precondition이 배포를 막는다. 같은 소스·SDK로 빌드하면 같은 ZIP을 만든다. 추가 IAM 정책은 모듈이 직접 정의하므로 별도 정책 JSON 입력은 필요 없다. 기존 DR 역할의 STS/OIDC 정책은 보존하고 새 함수 로그 기록만 추가한다. DB DR 전용 정책에서 EC2 SG 조회·ingress 제거 권한은 삭제했다.

권한 정의 근거: [EC2 서비스 권한](https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonec2.html), [CloudWatch Logs 서비스 권한](https://docs.aws.amazon.com/service-authorization/latest/reference/list_logs.html). 자동 정책 분석 도구는 이 환경의 pip·venv 부재로 설치할 수 없어 공식 서비스 권한 JSON과 IAM Access Analyzer로 검증했다.

원본 RDS 주소는 실제 Terraform 출력에서 전달한다. DB DR Lambda에는 SG ID를 전달하지 않는다. 별도의 네 단계 수동 스크립트가 사용하는 루트 db_dr_network 출력은 보존한다. 기존 VM·Gateway Lambda 코드는 변경하지 않으며, 앞단 상태 머신의 Gateway 성공 경로에 DB 자동 시작만 추가한다. `prepare`에서 Azure VM 사고번호 잠금과 선점 기록만 생성한다. app-start 지원 파일은 DB 인계 후 start_app에서 설치·검사한다. Azure 컨테이너 사전 중단·실행 여부 검사는 하지 않는다. 앱 기동 실패 시 후보 컨테이너 정리 동작은 유지한다. Terraform apply 자체는 이 작업을 시작하지 않는다.

## 검증 상태와 현재 운영 영향

- 기존 버전은 운영에 배포되어 prepare까지 실행한 이력이 있다. 이것이 새 코드의 배포·cutover 통합 성공을 의미하지 않는다.
- 이번 수정은 콘솔 비교 요약, callback 대기·승인·거절·중복/다른 실행 차단, 수동 보정 이후 최신 기준 사용, SG·세션 검사 없는 전환, 사고번호 잠금 유지·전환 중 Azure 데이터 변경 중단을 로컬 테스트한다.
- 현재는 새 코드 배포 전이다. ZIP을 다시 빌드하고 의도한 DB DR 제어 자원 변경만 포함된 배포 계획을 검토해야 한다. 새 코드 적용은 실제 DR 실행과 별개이며 Case 4 판단·양쪽 쓰기 통제는 담당자가 유지한다.
- 실제 Azure Key Vault 값·권한·VM/DB 연결은 실행 환경에서 확인한다. 비밀번호를 저장소·입력 JSON·보고서에 넣지 않는다.
- AWS 배포 준비와 DR 실행 준비는 다르다. 새 코드의 실제 Lambda→Azure→DB→앱 자동 전환은 별도로 통합 검증해야 한다. 자동 SQL·API 쓰기 테스트는 하지 않으며 실제 화면 등록은 담당자가 확인한다.

`false`로 배포를 비활성화하면 이미 관리 중인 자동화 자원이 삭제될 수 있다. DB·구독의 런타임 변경이나 VM 실행 잠금이 자동 복원되는 것은 아니다. 이 Lambda 경로는 SG 런타임 변경을 수행하지 않는다. 복귀는 별도 정합성 검토가 필요하다.

## Run Command 권한 확인

이 코드는 DB가 사설망에 있어 기존 Azure VM을 실행기로 유지한다. 로컬 Azure CLI 사용자의 권한과 DR 앱 권한은 다르다. 기존 버전의 prepare 호출 이력과 새 코드의 cutover 통합 검증은 구분한다. 재구축·역할 변경 후에는 권한 전파를 확인한다.

```bash
# 조회만 수행
python3 infra/envs/aws-prod/db-dr-failover/tools/configure_run_command_access.py
# 역할이 없는 재구축 환경에서만 권한 설정 권한을 가진 담당자가 사용
python3 infra/envs/aws-prod/db-dr-failover/tools/configure_run_command_access.py --configure
```

필요 작업: Microsoft.Compute/virtualMachines/read, Microsoft.Compute/virtualMachines/runCommands/read, Microsoft.Compute/virtualMachines/runCommands/write. 기존 VM의 전원 API·삭제·네트워크 변경 권한은 필요하지 않다. 이 권한은 Azure에 직접 설정했으며 AWS Terraform state가 관리하는 자원은 아니다. 재구축 시 위 도구로 확인·설정한다.


## 계정 차단과 복귀

[변경] : petclinic_app 차단은 사고번호별 aws-account-before.json에 기존 LOGIN 상태·계정 OID를 보존한다. 실패·승인 거절 시 자동 LOGIN 복구는 하지 않는다. AWS RDS·관리자 Secret·권한에 접근할 수 없으면 차단 성공으로 처리하지 않고 중단한다. AWS에 접근 불가능한 Case 4의 외부 격리 판단을 자동 승인으로 대체하지 않는다.

기존 차단 기록이 없는 prepare 완료 기록은 새 계정 차단 코드의 cutover에 재사용할 수 없다. 이미 완료된 사고번호를 재사용하지 않는다. 현재 Azure 구독은 이전 복귀 작업에서 중단된 상태이므로 다음 DR 실행 전 데이터·복제 재준비가 별도로 필요하다. 이 코드 수정 자체로 복제를 재개하지 않는다.

복귀 시 데이터 정합성·단일 쓰기 대상과 모든 기존 세션 종료를 검토한 후 담당자가 원래 LOGIN 상태를 복원한다. 일반 Terraform apply는 DB 역할의 LOGIN 상태를 복원하지 않는다. 이 변경은 자동 Failback 구현이 아니다.


### 데이터 비교 요약 범위

[변경] : 콘솔의 comparison은 AWS·Azure 각각의 행 수, 테이블별 일치 여부, 불일치 테이블 목록 세 가지로 제한한다. status는 이 결과의 전체 요약(MATCH/MISMATCH/UNCONFIRMED)이다. SHA-256은 내부 내용 비교에만 사용하며 요약에 원문 해시는 표시하지 않는다. 건수가 같아도 내용이 다르면 불일치다. 조회 실패·누락은 match=null/UNCONFIRMED이며 일치로 간주하지 않는다.

계정 차단 결과는 ReviewComparison Output의 aws_write_fence에 별도로 표시한다. 원본·복제 메타데이터는 비교 요약에서 제외하지만 내부 진단·구독 상태·전환 무결성 검사에는 유지한다. 승인 대기 상태에는 원본 prepare 전체를 복사하지 않는다. 기존 실행 이력과 VM 진단 기록에는 내부 조회 증거가 남을 수 있다.


## 전환 직전 두 항목 확인·승인

[변경] : 데이터 비교 승인 다음에 preflight를 읽기 전용 실행한다. ReviewPreflight / WaitForPreflightApproval에서 AWS petclinic_app의 세션·미결 트랜잭션 상태와 Azure 구독·복제 테이블 상태만 본다. 같은 승인 Lambda에 stage=preflight, decision=approve를 제출해야 cutover로 진행한다. stage=comparison인 첫 승인 요청은 두 번째 승인에 사용할 수 없다.

사람의 확인 대기 중 상태가 변하면 안 되므로 cutover에서 같은 두 항목을 다시 검사한다. 내부 preflight_id는 자동 전달하며 수동 해시 입력·추가 만료 제한은 없다. 조회 단계에서는 데이터 스냅샷·구독 중단·시퀀스 변경을 하지 않는다. cutover 내부 데이터 보존 검사·verify_db_handoff.py의 앱 기동 직전 인계 확인은 유지한다.


## 구독 중단·시퀀스 보정 검증 보고서

[변경] : cutover 결과의 verification.subscription_stop에 워커 수·행 수·내용 일치 여부·복제 오류 통계의 전후 값과 증감을 기록한다. verification.after_sequence는 시퀀스 보정 이후 업무 데이터 추가 대조 결과다. 성공 시 handoff_id를 생성하고 앱 기동 검사에서 사용한다. 자동 CRUD와 스키마·제약조건·시퀀스 권한 사전 검사 함수는 제거했다.

Lambda 콘솔 → 모니터링 → CloudWatch 로그에서 event=db_dr_verification을 확인한다. 같은 지표는 Step Functions RunDbStep(cutover) Output의 evidence.remote.verification, 최종 앱 단계 Output의 evidence.remote.verification에 있다. 인계 ID는 cutover의 handoff_id와 최종 앱 단계의 db_handoff_id다. 자동 생성되는 JSON 로그이며 별도 시각 대시보드는 아니다. 원격 실패 출력에 보고서가 있으면 실패 지표도 구조화 로그에 기록한다. SQL 오류 원문·인증정보·업무 행·해시 원문은 로그에 출력하지 않는다.


## Web·WAS 기동도 별도 승인

[변경] : DB cutover 완료 → ReviewAppStart → WaitForAppStartApproval → AppStartDecision → AppHandoff → start_app 순서다. DB 전환이 성공해도 앱 기동 허락 전에는 이 실행에서 컨테이너 시작 명령을 실행하지 않는다. 같은 승인 Lambda에 stage=app_start를 명시해 승인한다. 데이터 비교·전환 직전 상태 승인 요청을 재사용할 수 없다. 따라서 수동 승인은 전체 세 번이다.

기동 허락 후 app_worker.py가 인계 ID·완료 기록을 검사하고 기존 app-start가 verify_db_handoff.py로 실제 구독 중단·워커 0을 재검증한다. readiness·API 읽기는 기존 기동 경로를 사용한다. 기동 거절·실패 시 DB·계정·구독 자동 원복은 없으며 복귀는 별도다. 운영 배포·DR 실행은 코드 수정과 별개다.
