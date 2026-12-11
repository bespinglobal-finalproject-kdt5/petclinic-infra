# 전체 DR 콘솔 자동화

PDF 「Azure DR Failover 담당자 런북 · Git Bash」의 Step 1~7을 Lambda·Step Functions로 옮긴다. 팀원 앞단 ZIP과 DB 소스는 변경하지 않는다. 이 모듈은 **새 코드이며 아직 운영 배포하지 않았다.** 기본 활성화 값은 false다.

## 폴더·연결

- 기존 [dr-activation](../dr-activation/main.tf): VM·Gateway 준비 코드를 그대로 사용한다.
- 기존 [db-dr-failover](../db-dr-failover/README.md): 계정 차단·비교·세 번의 승인·DB 전환·앱 기동을 그대로 사용한다.
- 새 dr-orchestration: DNS 백업, 두 실행 완료 대기, 서비스 검증, DNS 승인·전환·외부 검증만 담당한다.

시작 Lambda가 식별자를 자동 생성한다. 기존 DB가 식별자를 필요로 하므로 내부적으로 전달하지만 담당자는 사고번호를 입력하지 않는다. 앞단이 이미 DB를 시작하므로 상위 실행은 **새 DB 실행을 만들지 않고 앞단 출력의 ExecutionArn을 기다린다.** 앞단만 SUCCEEDED라고 전체 성공은 아니다.

## 콘솔 실행 순서 — 배포 완료 후

리전은 버지니아(us-east-1). DR 선언·실행 권한이 있는 담당자만 사용한다.

1. Lambda `petclinic-dr-orchestration-start` → 테스트 이벤트:

   ```json
   {"dr_declared": true}
   ```

   반환한 execution_arn을 Step Functions에서 연다. 클릭 자체가 선언 승인이고, 별도 자동 장애 감지는 하지 않는다. 이미 진행 중인 상위 실행이 있으면 중복 시작을 거부한다.
2. 자동: 운영 공개 Hosted Zone의 A·AAAA 원본을 실행 이력 `BackupDNSResult`에 백업 → 기존 앞단 시작 → VM Running·Gateway 생성/구성·고정 IP 확인 → 기존 DB 실행 완료 대기.
3. 기존 DB 승인 세 번은 **기존** `petclinic-db-failover-approval`에서 수행한다. 상위 실행 `front.db_execution_arn`이 승인 대상 DB ARN이다. comparison → preflight → app_start 순서이며 기존 사용법은 변경하지 않는다.
4. 자동: Gateway backend `10.30.0.4` Healthy, Azure IP에 도메인 SNI로 HTTPS 접속, `/petclinic/` 200, `/readyz` UP, `/petclinic/api/vets` 비어 있지 않은 배열 확인. 인증서 검증을 끄거나 운영 DNS를 미리 변경하지 않는다.
5. `WaitForDNSApproval`에서 멈춘다. **자동 API POST는 없다.** 담당자가 Azure 화면에서 직접 등록·조회를 확인한다. 브라우저에서 Azure 경로로 접속하기 위한 로컬 hosts 변경은 별도일 수 있으며 Lambda가 PC 설정을 바꾸지는 않는다.
6. Lambda `petclinic-dr-orchestration-approval` → 테스트:

   ```json
   {"execution_arn":"상위 실행 ARN", "decision":"inspect"}
   ```

   DNS 백업·변경 배치·Azure IP·검증 결과를 확인한다. 반환된 `dns.sha256`을 아래에 복사한다.

   ```json
   {
     "execution_arn":"상위 실행 ARN",
     "decision":"approve",
     "stage":"dns",
     "plan_sha256":"inspect에서 확인한 dns.sha256",
     "manual_write_confirmed":true
   }
   ```

   거절하려면 `decision: reject`, `stage: dns`로 실행한다. 거절은 DNS만 보류하며 DB를 원복하지 않는다.
7. 자동: Gateway·HTTPS 재확인 → 현재 DNS와 백업 동일 여부 재확인 → PDF와 같은 A·AAAA DELETE + Azure A(TTL 60) CREATE 단일 배치 제출 → INSYNC 대기 → 공개 Cloudflare 리졸버의 A=Azure IP·AAAA 없음 확인 → Lambda 기본 DNS 결과와 HTTPS 연결도 Azure인지 확인 → SUCCEEDED.

Lambda는 짧게 조회하고 Step Functions가 대기를 유지한다. 전체 제한은 24시간이며 실패·시간 초과 시 자동 failback하지 않는다. DNS 캐시는 남아 있을 수 있어 SUCCEEDED가 모든 사용자 캐시 만료를 뜻하지 않는다. 외부 검증은 Lambda 실행 환경 및 공개 리졸버 기준이다.

## 런북 보존 및 운영 전제

- 백업 후 DNS 변경 감지 시 중단. Traffic Flow 관리 레코드는 제외. 공인 IP는 실행마다 Azure 조회값을 사용한다.
- DNS 변경은 PDF처럼 기존 A·AAAA를 모두 제거하고 IPv4 A 하나로 변경한다. AAAA를 AWS에 남기지 않는다.
- 백업은 Step Functions Standard 실행 이력에 남는다(영구 보관 저장소는 아님). 조직 보존 기간에 맞춰 이력/백업을 별도 보관한다.
- DNS 변경 응답이 유실되거나 변경 후 실패하면 **무조건 재실행/Redrive하지 않는다.** Route 53 변경 이력·실행 이력의 change_id와 현재 레코드를 먼저 확인한다. 자동 원복·복귀 코드는 없다.
- DR 동안 일반 운영 Terraform apply·DNS 변경 자동화는 중단한다. 기존 Terraform은 AWS CloudFront A·AAAA를 관리하므로 일반 apply가 AWS로 되돌릴 수 있다. 이 모듈은 외부 배포 파이프라인을 강제로 정지시키지 않는다.
- 앞단 직접 실행과 이 상위 시작 Lambda를 병행하지 않는다. DB의 기존 사고번호 잠금은 그대로 유지한다.
- **현재 Azure 구독 재준비 및 이전 사고 잠금 정리는 별도 준비 작업이다.** 이 모듈은 기존 데이터 차이·비활성 구독을 자동 복구하거나 승인 검사를 우회하지 않는다.
- 기존 Azure 서비스 주체에 `Microsoft.Network/applicationGateways/backendHealth/action`이 필요하다. 기존 VM·Gateway GET 권한 및 Entra 연합 설정을 보존한다. DNS 역할에는 Azure 권한이 없다.

## 배포 담당자 작업 — DR 당일 조작과 구분

운영자가 DR 중 PowerShell·SSH를 실행하지 않도록 사전 배포한다. 개발/배포 파이프라인은 `tools/build.py`로 패키징 후 `enable_dr_orchestration=true`의 최신 plan을 검토하고 apply해야 한다. 기존 SDK와 Azure 클라이언트를 팀원 ZIP에서 그대로 가져오며 원본 ZIP은 수정하지 않는다. 소스·팀원 ZIP·빌드 해시가 다르면 Terraform이 거부한다.

기본 false이므로 기존 운영 apply에서 새 Lambda를 실수로 배포하지 않는다. DB 비활성화 상태에서는 상위 모듈도 생성하지 않는다. 별도 모듈이지만 기존 aws-prod state에서 관리한다.

## 검증

Python 구문, 상태 전이, Terraform validate를 검사한다. 실제 AWS·Azure DR, DNS 변경, DB 작업, 합성 쓰기는 검증을 위해 실행하지 않는다. 운영 plan·Azure RBAC·실제 응답 검증은 배포 전 확인이 필요하다.
