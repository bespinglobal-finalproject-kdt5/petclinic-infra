# DB 전용 Lambda 파일·실행 명령 · 미배포 검증 후보

2026-12-11 조회 기준: 기존 버지니아 DR Lambda 정상, Azure Pet-DR-vm Running, 기존 Compose·Key Vault 연동 확인. Azure DR 앱에 VM 한정 Run Command 역할 할당·재조회 완료. 새 파일은 로컬 계약 테스트만 통과했으며 클라우드 배포·격리·구독 중단·시퀀스 변경·WAS 재기동은 실행하지 않았다. 실습 DB에서 통합 검증한 뒤 운영 전환에 사용한다.

추가 DB 서비스나 DR 업무 테이블을 생성하지 않는다. 업무 DB는 기존 AWS RDS PostgreSQL 16과 Azure PostgreSQL을 그대로 사용한다. 중복 실행 잠금은 단일 Azure DR VM의 flock·영구 실행 기록, 진행 이력은 Step Functions·Azure managed Run Command에 보관한다. VM 디스크가 소실되거나 다른 VM으로 전환하면 잠금은 승계되지 않으므로 기존 전환 상태를 조사한 뒤 복구해야 한다.

## 현재 계정 기준 테스트·향후 전환

현재 확인한 운영 Blue WAS는 AWS RDS에 `petclinic` 마스터 계정으로 직접 접속한다. 향후 `petclinic_app`·Proxy로 전환할 계획이나 아직 운영 적용되지 않았다. 따라서 현재 테스트 기본 차단 대상은 `petclinic` 업무 접속이다. `petclinic_app`만 차단해서는 현재 WAS 쓰기를 막을 수 없다.

이 코드에서 “마스터를 막는다”는 계정 전체 NOLOGIN이 아니라 **EKS·Proxy의 DB 접속 경로 차단 + 업무 VPC(10.10.0.0/22)의 petclinic 일반 세션 종료**다. 관리 경로의 petclinic 접속과 petclinic_azure 복제 연결은 유지한다. 계정 자체는 로그인 가능하므로 관리·빌드·배치 등 다른 경로의 쓰기 중단은 별도로 확인해야 한다. 코드 수정만 완료했으며 실제 마스터 차단을 실행한 상태는 아니다.

통제 DR 테스트는 가능하다. 업무 쓰기 차단 → 마지막 복제 적용·데이터 확인 → ④ 손실·격리 판단 → Azure petclinic_sub DISABLE·워커 0 → 시퀀스 보정·검증 → Azure WAS 기동 순서다. 실제 리전 장애에서 원본 조회가 실패하면 최종 일치·무손실을 증명한 것으로 처리하지 않는다.

최근 Azure 실제 조회: PostgreSQL 16.15, 접속 계정 petclinic, petclinic_sub 활성·워커 1개, 원본 연결 사용자 petclinic_azure. AWS DB 내부 역할·세션 SQL 조회는 실패했으므로 로그인 속성·권한까지 검증됐다고 보고하지 않는다. petclinic_azure를 먼저 비활성화하거나 복제 연결을 종료하지 않는다. 계정을 정지하는 대신 마지막 적용 확인 후 Azure 구독만 중단한다.

현재 입력:

```bash
python3 tools/operator.py prepare-input "$INCIDENT" --source-workload-user petclinic
```

WAS의 petclinic_app 전환을 실제 확인한 뒤에만 사용하는 입력:

```bash
python3 tools/operator.py prepare-input "$INCIDENT" --source-workload-user petclinic_app
```

생성된 prepare.json의 source_workload_user를 결과 보고서와 대조한다. 같은 사고번호의 기존 입력·실행 기록을 수정해 재제출하지 않는다. 계정 전체 NOLOGIN 방식은 별도 관리자·복구 수단과 RDS 권한을 먼저 검증해야 하며 현재 코드에는 포함하지 않는다.

## 파일 역할

- src/lambda_function.py: AWS 격리·Azure 원격 작업 요청·조회
- src/worker.py: DB 전환·시퀀스·SQL CRUD·인계 증거
- src/app_worker.py: 기존 후보 컨테이너 중단·기동 담당
- src/patch_start_dr.py, src/verify_db_handoff.py: 최초 prepare에서 app-start 설치·기동 전 DB 증거 검사
- src/probe.py: 읽기 전용 DB 조회·업무 데이터 해시
- tools/build.py: 배포 ZIP·해시 manifest 생성
- tools/operator.py: 실행 입력·보고서 처리
- tools/configure_run_command_access.py: Azure DR 앱의 VM 한정 명령 권한 설정·조회

`prepare`도 실제 AWS SG 규칙 제거·원본 업무 세션 종료·Azure 테스트 Web/WAS 중단을 수행한다. 조회 전용 명령이 아니다. 기존 운영 DB로 바로 연습하지 않는다. 자동 차단 범위는 기존 EKS·Proxy 경로뿐이며 관리·빌드·배치의 미래 쓰기까지 증명하지 않는다. ④에서 다른 쓰기 경로와 AWS 복구 시 재쓰기 금지 근거를 반드시 검토한다.

`cutover`는 ④ 승인된 동일 증거만 사용한다. DB 담당은 구독 DISABLE → 워커 0 → 자동 ID 7개 시퀀스 보정 → 스키마·권한 검사 → owners 자동 ID SQL CRUD → ready_for_app·handoff_id 증거 생성까지만 수행한다. 상태 머신은 이 증거를 컨테이너 담당 start_app 단계로 전달하고, 컨테이너 담당이 기존 start-dr.sh app-start를 호출해 Web/WAS 기동·readiness·API 읽기를 검증한다. 사용자 API 쓰기 테스트는 포함하지 않는다. VM·Gateway 기동, DNS 전환, 역복제·복귀는 포함하지 않는다.

## DB·컨테이너 담당 분리와 자동 연결

```text
기존 팀원 Lambda: Azure VM·Gateway 준비 (기존 절차 유지)
→ 컨테이너 담당 app_worker.py: quiesce에서 app-start 자동 설치·검사 후 후보 Web/WAS 중단
→ DB 담당 worker.py: AWS 업무 쓰기 격리 확인·복제 상태 수집
→ ④ 담당자 수동 판단·승인
→ DB 담당 worker.py: 구독 중단·시퀀스 보정·DB CRUD
→ DB 완료 파일의 ready_for_app=true·handoff_id 생성
→ 상태 머신 AppHandoff가 start_app 단계로 증거 전달
→ 컨테이너 담당 app_worker.py
→ 기존 /opt/petclinic-dr/start-dr.sh app-start 호출
→ verify_db_handoff.py가 증거·구독 중단 상태를 읽기 전용 재확인
→ 기존 Compose 기동·readiness·API 검사 재사용
```

기존 start-dr.sh failover 모드는 구독 중단·시퀀스 보정을 포함하므로 이 흐름에서는 호출하지 않는다. 새 app-start 모드는 DB 변경 SQL 없이 기존 인증·이미지·Compose 기동·검사 코드를 재사용한다. 기존 failover 모드는 보존하지만 두 경로를 혼용하지 않는다. DB가 실패하면 컨테이너 기동 단계로 넘어가지 않고, 기동 실패 시 DB를 되돌리지 않고 후보 컨테이너만 중단한다.

현재 실제 VM 스크립트·배포된 Lambda는 변경하지 않았다. 새 자동화의 prepare 실행 시 패치를 자동 설치한다. apply만으로는 VM 파일·컨테이너·DB를 변경하지 않는다.

## 0. 로컬 파일 저장·검사

소스는 src/, 빌드·운영 도구는 tools/에서 관리한다. 기존 scripts/는 변경하지 않았다. 테스트 코드는 요청에 따라 제거했다.

```bash
cd /home/mansu/Project/petclinic/petclinic-infra/infra/envs/aws-prod/db-dr-failover
PYTHONDONTWRITEBYTECODE=1 python3 tools/build.py
```

`tools/build.py`는 로컬 인프라 저장소의 기존 `dr-activation/dist/dr-failover-start.zip`에서 boto3·botocore 1.44.22와 의존성을 재사용한다. 팀원 Lambda 코드 자체는 복사하지 않는다. 해당 ZIP이 다른 위치라면 `python3 tools/build.py --sdk-zip /실제/기존/dr-failover-start.zip`으로 지정한다. SDK 없이 런타임 내장 boto3만 사용하는 ZIP을 만들지 않는다.

## 1. 배포 전 권한·환경 준비

아래 항목은 아직 반영하지 않았다. 권한이 없는 상태에서는 실행할 수 없다.

- 기존 DR 실행 역할의 OIDC subject는 유지한다. Terraform이 새 로그 스트림·서울 RDS SG 차단 권한을 추가하며 기존 정책을 덮어쓰지 않는다.
- DB 전용 상태 머신 역할과 새 함수만 호출할 정책은 Terraform이 별도로 관리한다. 기존 VM/Gateway 상태 머신의 역할·정책은 수정하지 않는다.
- Azure DR 앱에는 PetClinic-DR-VM-RunCommand 사용자 지정 역할을 DR VM 하나에 할당했다. VM 조회·Managed Run Command 조회/쓰기만 포함한다. VM 시작·종료·삭제 권한을 추가할 필요는 없다. 로컬 CLI 로그인 사용자의 Owner 권한과 앱 권한은 서로 다르다.
- VM 관리 ID가 기존 Key Vault의 `pg-admin-user`, `pg-admin-password`를 읽을 수 있어야 한다. 원본 세션 종료·대조를 자동화하려면 같은 Vault에 `aws-pg-admin-user`=`petclinic`, `aws-pg-admin-password`가 별도로 필요하다. 비밀번호를 Run Command·Lambda 입력·Notion에 넣지 않는다. 없으면 원본 조회·세션 종료는 UNCONFIRMED로 보고하고 ④에서 판단한다.
- VM·이미지는 사전에 준비한다. 기존 WAS가 자동 ID를 쓰는 실제 운영 이미지인지 팀에서 고정한다. 준비 단계는 기존 Azure 테스트 컨테이너를 중단한다. DNS는 아직 AWS를 가리키고 있어야 하며 Azure VM에 직접 업무 요청이 들어오지 않아야 한다.
- Azure SQL은 기존 설정과 맞춘 `sslmode=require`다. 인증서 호스트 검증(`verify-full`)과 CA 배포는 별도 강화 항목이다.

```bash
export AWS_PROFILE=petclinic-tf
export AWS_REGION=us-east-1
test "$(aws sts get-caller-identity --query Account --output text)" = 723926525504

# 현재 앱 권한 조회만 수행. ASSIGNED인지 확인한다.
python3 tools/configure_run_command_access.py
# 재구축 시 할당이 없다면 권한 담당자가 --configure로 설정한다.

# 비밀값이 아닌 이름만 확인한다. 누락 비밀번호는 담당자가 Key Vault 콘솔로 등록한다.
az keyvault secret list --vault-name kv-petclinic-dr-01 --query '[].name' -o tsv
```

## 1-1. app-start 자동 준비

별도 SSH 수동 패치는 필요 없다. prepare의 quiesce 단계가 src에 포함된 패치·검증 코드를 VM에 전달해 app-start 모드만 추가한다. 기존 start-dr.sh의 구조가 다르면 중단하고 AWS 쓰기 차단으로 넘어가지 않는다. 이 단계 자체는 DB SQL·컨테이너 기동을 하지 않는다. 준비 후 후보 Web/WAS만 중단한다. 다음 cutover 완료 후 같은 기존 스크립트의 app-start로 기동한다.

## 2. Terraform 관리 경계 · 현재는 코드만 구성

루트 `../db-dr-failover.tf`는 aws.us_east_1을 사용하며 기본 활성화 값은 true다. 별도 IAM 정책 JSON 입력은 제거했다. 필요한 추가 정책은 모듈에서 직접 정의한다. 소스와 ZIP·manifest가 불일치하면 plan이 중단된다. 로컬 입력에는 기존 공유 PROD 설정과 확인된 Azure ID를 사용한다. 공유 S3 입력 파일은 변경하지 않았다.

관리 자원: DB Lambda, 전용 CloudWatch 로그 그룹, 기존 Lambda 역할에 추가하는 DB 전용 정책, 전용 Step Functions 역할·호출 정책·상태 머신. 기존 dr_activation 역할 출력만 참조해 OIDC subject를 유지한다. 별도 Lambda 역할·Azure 앱·DynamoDB·PostgreSQL 업무 테이블은 생성하지 않는다.

RDS 주소와 RDS·EKS·Proxy SG ID는 Terraform의 실제 리소스 출력에서 받아 Lambda 환경변수로 전달한다. 기존 환경변수 JSON과 고정 SG ID를 복사하지 않는다. ZIP은 tools/build.py로 사전 빌드하며 Terraform은 dist/db-failover.zip의 체크섬으로 변경을 감지한다. ZIP 생성은 클라우드 배포가 아니다.

```bash
# 인프라 저장소 루트에서 수행하는 로컬 검사만 예시로 표시한다.
terraform fmt -check -recursive infra
terraform -chdir=infra/envs/aws-prod get
terraform -chdir=infra/envs/aws-prod validate
```

aws lambda create-function / update-function-code / create-state-machine 같은 수동 배포 명령은 사용하지 않는다. 배포가 별도로 승인된 때에만 운영 공유 입력·서비스 state로 루트 모듈의 활성화·변경 계획을 검토한다. 하위 모듈에서 독립 apply를 하지 않는다. Terraform 배포는 상태 머신 실행·DB 전환을 자동 시작하지 않는다.

모듈을 제거하거나 활성화 값을 false로 바꾸면 해당 자동화 자원·추가 정책이 제거될 수 있으나 DB·구독·SG의 런타임 변경을 자동 복원하지는 않는다. VM 실행 기록의 보존·복구는 별도 운영 범위다.

## 3. ②·③ 자동 실행 — 실제 차단이 발생함

```bash
export DB_DR_SM='arn:aws:states:us-east-1:723926525504:stateMachine:petclinic-db-failover'
export INCIDENT="DR-$(date -u +%Y%m%d-%H%M%S)"
python3 tools/operator.py prepare-input "$INCIDENT" --source-workload-user petclinic

aws stepfunctions start-execution --state-machine-arn "$DB_DR_SM" \
  --name "$INCIDENT-prepare" --input file://prepare.json > prepare-execution.json

# 실행이 SUCCEEDED인지 확인한다. RUNNING이면 기다린 뒤 다시 조회한다.
aws stepfunctions describe-execution \
  --execution-arn "$(python3 tools/operator.py execution-arn prepare-execution.json)" \
  > prepare-result.json
python3 tools/operator.py approval prepare-result.json
```

원본 접근이 불가해도 Azure 증거는 수집한다. `UNCONFIRMED`는 격리 성공이 아니다. Azure VM `/var/lib/petclinic-db-dr/active-incident`은 다른 사고번호·PC의 중복 전환을 막으며 완료·실패 후에도 남는다. 이미 시작한 작업을 새 사고번호로 반복 실행하거나 잠금을 지우지 않는다.

## 4. 데이터 손실 범위 판단 — 유일한 수동 승인

`prepare-result.json`의 source·network·tables_match·zero_loss_proven·Azure origin·오류 통계·마지막 메시지 기록을 검토한다. 마지막 수신 시각만으로 데이터 손실량·무손실을 단정하지 않는다. 원본 접근 불가라면 최종 대조 불가와 AWS 재쓰기 위험을 기록한다.

생성된 `cutover.json`의 `approval.reviewed_by`, `loss_assessment`, `source_fence_evidence`를 실제 검토 내용으로 채운다. 수용 결정 후에만 `accept_data_loss_and_split_brain_risk`를 true로 바꾼다. 증거 해시는 수정하지 않는다. 승인 입력은 실행 권한 보유자의 StartExecution 호출과 CloudTrail·상태 머신 이력으로 감사한다. 별도 전자서명 인증 서비스는 아니다.

증거는 15분 이내만 유효하다. 만료·오류 시 입력 시각을 위조하거나 기록을 삭제하지 말고 담당자가 실제 상태를 조사한다.

```bash
# cutover.json은 편집기로 위 4개 승인 필드만 작성한다.
aws stepfunctions start-execution --state-machine-arn "$DB_DR_SM" \
  --name "$INCIDENT-cutover" --input file://cutover.json > cutover-execution.json
```

## 5. DB 완료 → 기존 Web/WAS 기동 자동 연결 결과 조회

```bash
aws stepfunctions describe-execution \
  --execution-arn "$(python3 tools/operator.py execution-arn cutover-execution.json)" \
  > cutover-result.json
python3 tools/operator.py result cutover-result.json
```

`SUCCEEDED`와 결과의 subscription_disabled·workers=0·sequence_corrected·validation.generated_id·was_ready를 확인한다. 테이블 행 CRUD는 삭제하고 커밋하지만 시퀀스 사용으로 번호 공백은 남는다. 업무 데이터·시퀀스 변경이 없는 테스트가 아니다. DNS 변경은 팀원 절차로 별도 인계한다.

실패·타임아웃 시 SG·구독·시퀀스를 자동 복원하지 않는다. VM `/var/lib/petclinic-db-dr/`의 사고번호별 JSON 기록·Azure managed Run Command `dbdr-<소문자 사고번호>-prepare|cutover` 상태를 확인한다. `subenabled`와 복제 워커·WAS 실행 상태를 직접 조사한다. 임의 잠금 삭제·같은 요청 재제출·구독 ENABLE·AWS SG 복원은 금지한다. 원본·Azure 데이터 정합성을 확인한 별도 복귀 절차가 필요하다.

DR 실행으로 제거한 SG 규칙은 일반 aws-prod Terraform 배포에서 다시 생성될 수 있다. DR 실행 중에는 일반 운영 apply를 반복하지 말고, AWS 복귀 시점의 쓰기 차단·데이터 정합성을 별도 검토한다.
