# 기존 자원을 사용하는 DB DR 네 단계 · Azure VM/VPN 경로

## 실행 구조

```text
로컬 WSL
 ├─ AWS CLI: 계정 확인·RDS SG 조회/차단
 ├─ SSH → Azure Pet-DR-vm → 기존 VPN → AWS RDS: SQL 조회·세션 종료
 └─ Azure VM Run Command → Pet-DR-vm → Azure DB: 구독 중단·WAS 기동·쓰기 검증
```

AWS SQL에는 SSM·AWS 관리 EC2·kubectl을 사용하지 않는다. Azure VM에 스크립트 파일을 설치하지 않고 실행 시 코드를 전달한다.

## 파일 역할과 읽는 순서

이 폴더의 Python 자동화는 이번 대화에서 작성한 코드다. 아래 공통 파일도 필요한 구성 요소이므로 삭제하지 않는다.

| 읽는 순서 | 파일 | 역할 |
|---|---|---|
| 1 | [aws_write_fence.py](aws_write_fence.py) | 기존 RDS SG의 EKS/Proxy 허용 규칙 2개 백업·제거, 기존 업무 연결 종료·확인 |
| 2 | [compare_replication.py](compare_replication.py) | AWS→Azure→AWS 순서로 기존 9개 업무 테이블 전체 행 해시/건수 대조 |
| 3 | [disable_subscription.py](disable_subscription.py) | 대조 재확인 후 Azure Web/WAS 중단, petclinic_sub DISABLE·워커 0 확인 |
| 4 | [verify_azure_write.py](verify_azure_write.py) | 기존 Compose로 운영 WAS 기동·readiness·DB CRUD 검증 |
| 5 | [_steps.py](_steps.py) | entry·previous·StepCloud: 실행 옵션, 보고서, 단계 순서, SG 검사와 비교 흐름 |
| 6 | [db_dr.py](db_dr.py) | Cloud: AWS/Azure CLI 호출, Azure VM SSH로 AWS SQL 전달, Azure Run Command 결과 수신 |
| 7 | [remote.py](remote.py) | source_auth·azure_auth·sql·data_snapshot·inspect: 메모리 인증, DB 접속·조회 |
| 8 | [_step_remote.py](_step_remote.py) | step_main·terminate_business_connections·disable·start_and_write·crud_sql: 실제 원격 작업 |

파일을 읽는 순서와 실행 순서는 다르다. 실행은 1~4의 진입점만 순서대로 호출한다. 공통 모듈은 별도로 실행하지 않는다.

예: verify_azure_write.run → _steps의 선행 보고서·AWS 차단 확인 → Cloud.target → Azure Run Command → _step_remote.step_main(action=write) → start_and_write → crud_sql.

## 인증과 기존 자원

- AWS 계정 723926525504, 프로필 my-prod-login, 서울 ap-northeast-2.
- Azure 구독 b560586a-65a7-4ad6-9301-a7ae749b0155, FINAL/Pet-DR-vm, 사설 IP 10.30.0.4.
- SSH 키는 기존 DR-DB-key.pem을 사용한다. 공인 IP는 Azure CLI의 실제 VM 값으로 조회한다.
- SSH는 StrictHostKeyChecking=yes로 기존 known_hosts를 검증한다. 호스트 검증을 끄거나 자동 수락하지 않는다.
- Windows 공유 경로의 키 권한을 바꾸지 않는다. 임시 0600 사본을 만들고 사용 후 제거한다.
- AWS RDS는 petclinic-db.ctxvni2x7reb.ap-northeast-2.rds.amazonaws.com / petclinic.
- 기본 계정 petclinic의 비밀번호는 실행할 때 터미널에 숨김 입력한다. 코드·명령행·보고서·Azure Run Command 로그에 넣거나 VM 파일로 저장하지 않는다. 암호화된 SSH 표준입력으로만 전송한다.
- 비밀번호가 같다고 가정해 Azure Key Vault 계정을 AWS에 재사용하지 않는다.
- 조회 검증은 기존 AWS Secret 이름을 --aws-db-secret으로 지정할 수도 있다. 현재 기존 앱 Secret petclinic/prod/db/app의 계정은 petclinic_app이다. 이 계정으로 업무 차단/최종 대조 성공을 발급하지 않는다.
- Azure PostgreSQL은 sample-kc-dev-db-1.postgres.database.azure.com / petclinic. 기존 VM 관리 ID와 kv-petclinic-dr-01의 pg-admin-user/password를 사용한다.
- 로컬 Azure 로그인과 VM 관리 ID 로그인은 별개다. 새 계정·Secret·DB 객체를 만들지 않는다.

## 네트워크 전제

현재 Terraform 출력의 RDS SG TCP 5432에는 Azure VM 10.30.0.4/32와 복제용 10.30.0.32/27이 허용돼 있어야 한다. Azure→AWS 경로는 10.10.0.0/22 → VPN Gateway, AWS 반환 경로는 10.30.0.0/24 → 기존 VGW다.

①은 같은 출력의 EKS SG와 Proxy SG의 기존 허용 규칙만 제거한다. Azure VM·복제·관리 EC2 규칙은 유지한다. SG 변경만으로 기존 연결 종료를 가정하지 않고 서비스 VPC 10.10.0.0/22의 일반 DB 세션을 종료한다. 관리 연결과 복제 walsender는 종료하지 않는다.

각 SQL의 현재 관리 연결은 pg_backend_pid()로 제외한다. 같은 Azure VM의 다른 관리 세션까지 일괄 무시하지 않는다. 다른 연결/미해결 prepared transaction이 남으면 운영자가 식별·처리해야 한다.

## Terraform 출력 준비

네 단계 스크립트는 각 실행에서 `terraform output -json db_dr_network`로 현재 RDS·EKS·Proxy SG ID를 읽는다. 기본 Terraform 루트는 저장소의 `infra/envs/aws-prod`이며, backend 조회에도 스크립트의 `--profile`을 사용한다. Terraform 실행 파일은 `--terraform`, 초기화된 운영 루트 경로는 `--terraform-dir`로 지정할 수 있다. 전체 state나 비밀값을 JSON으로 내보내지 않는다.

배포 담당자는 공유 서비스 backend에 연결된 루트에서 새 `db_dr_network` 출력이 state에 반영된 계획을 검토·적용해야 한다. 이 문서의 명령 자체는 apply를 수행하지 않는다. 출력 추가 전의 state에서는 조회가 실패하며 고정 SG ID로 대체하지 않는다. 재구축 이후에도 최신 output이 state에 반영되어 있어야 한다. AWS 계정·서울 리전·SG ID 형식과 실제 RDS 부착 SG를 검증하고 불일치 시 중단한다. 알 수 없는 SG 허용 경로도 기존처럼 중단한다.

출력은 차단 대상 SG만 동적으로 제공한다. 기존 관리·복제 CIDR 및 SQL의 서비스 VPC CIDR 검증은 유지하므로, 네트워크 주소 계획까지 변경한 재구축에서는 해당 전제도 별도 검토한다.

## 먼저 조회만 실행

WSL의 저장소 루트에서 실행한다. 아래 변수는 현재 알려진 Windows 키 경로이며 다른 키를 사용하면 경로만 바꾼다.

```bash
cd /home/mansu/Project/petclinic/petclinic-infra
DR_SSH_KEY=/mnt/c/Users/mansu/.ssh/DR-DB-key.pem
DR_SSH_HOSTS=/mnt/c/Users/mansu/.ssh/known_hosts

python3 scripts/db-dr/compare_replication.py --check --incident DR-CHECK-001 \
  --az /home/mansu/.local/bin/az \
  --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
```

AWS RDS 관리자 비밀번호를 숨김 입력한다. 키를 ~/.ssh/DR-DB-key.pem, 검증한 호스트를 ~/.ssh/known_hosts에 이미 두었다면 두 SSH 옵션을 생략할 수 있다.

기존 앱 Secret으로 읽기만 확인하려면 위 명령에 --aws-db-secret petclinic/prod/db/app을 추가한다. 앱 Secret 비밀번호를 출력하지 않는다.

--check는 조회만 수행하며 OBSERVED_ONLY가 단계 성공을 의미하지 않는다. ② 보고서의 tables_match와 different_tables를 확인한다. 불일치는 자동으로 수정하지 않는다.

## 승인된 통제 리허설 실행

관리/빌드 EC2·배치·다른 관리 경로의 업무 쓰기를 담당자가 금지한 뒤 같은 사고번호와 보고서 폴더로 실행한다. --writers-stopped는 이 인계 확인이며 실제 차단 자체를 대신하지 않는다. 각 명령이 성공해야 다음 단계로 진행한다. 모두 AWS 관리자 petclinic의 비밀번호를 숨김 입력한다.

```bash
python3 scripts/db-dr/aws_write_fence.py --apply --incident DR-TEST-001 --writers-stopped --az /home/mansu/.local/bin/az --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
python3 scripts/db-dr/compare_replication.py --apply --incident DR-TEST-001 --az /home/mansu/.local/bin/az --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
python3 scripts/db-dr/disable_subscription.py --apply --incident DR-TEST-001 --az /home/mansu/.local/bin/az --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
python3 scripts/db-dr/verify_azure_write.py --apply --incident DR-TEST-001 --az /home/mansu/.local/bin/az --ssh-key "$DR_SSH_KEY" --ssh-known-hosts "$DR_SSH_HOSTS"
```

성공 상태:
1. EKS_PROXY_DB_NETWORK_FENCED
2. STOPPED_BUSINESS_TABLES_MATCH
3. SUBSCRIPTION_DISABLED_WORKERS_ZERO
4. AZURE_WAS_UP_DB_CRUD_VERIFIED

## 검증 범위와 제외 사항

- 기존 owners, pets, roles, specialties, types, users, vet_specialties, vets, visits의 전체 행 해시·건수를 비교한다.
- 표식 테이블을 만들지 않으므로 특정 최종 commit LSN을 증명했다고 보고하지 않는다. 실제 업무 쓰기 차단 유지가 전제다.
- 시퀀스 검사·setval·nextval·자동 보정은 하지 않는다.
- ④는 명시적 음수 ID로 owners INSERT→SELECT→UPDATE→DELETE를 한 트랜잭션에서 실행·커밋한다. 실패하면 전체 롤백된다. 테스트 행 부재와 전후 해시를 재확인한다. API 자동 ID 발급 검증은 아니다.
- Argo CD·HPA·AWS Deployment를 조회하거나 수정하지 않는다. 차단한 SG를 Terraform apply 등으로 되살리지 않는다.
- 시퀀스 보정이 포함된 기존 start-dr.sh failover는 호출하지 않는다.
- LB 수동 기동·DNS 변경은 별도다.
- SSM 의존성은 없지만, AWS RDS/VPN/EC2 제어 API 접근은 필요하다. 서울 광역 장애의 AWS 확인 불가 강제 전환은 별도 경로다.

## 실패·복원

보고서는 db-dr-reports/<사고번호>/에 저장한다. --reports로 바꿀 때는 네 단계에서 같은 경로를 사용한다.

①은 규칙과 복원용 입력을 01.network-before.json / 01.network-restore.json에 먼저 저장한다. ③·④ 실패/타임아웃은 이미 구독 중단·WAS 기동이 됐을 수 있다. .started 파일을 삭제해 반복 실행하지 말고 --check와 실제 자원 상태로 조사한다. 로컬 기록은 다중 PC의 중앙 실행 잠금을 대신하지 않는다.

Azure 운영 쓰기 시작 후 구독 ENABLE·AWS 규칙 복원은 자동 수행하지 않는다. Azure 쓰기 중단·데이터 정합성 검토를 거친 승인된 복귀에서만 아래 복원을 사용한다.

```bash
aws ec2 authorize-security-group-ingress --profile my-prod-login --region ap-northeast-2 \
  --group-id "$(python3 -c 'import json; print(json.load(open("db-dr-reports/DR-TEST-001/01.network-before.json"))["database_security_group"])')" \
  --ip-permissions file://db-dr-reports/DR-TEST-001/01.network-restore.json
```

## 코드 검사

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/db-dr -p 'test_*.py' -v
```

실제 조회 성공과 단위 검증, 운영 전환 실행 여부를 구분해 기록한다.

## 이번 검증 결과 · 2026-12-10

- 새 compare_replication.py --check를 실제 실행해 SSH→Azure VM→VPN→AWS RDS 조회 성공.
- AWS RDS에서 관측한 접속 출발지 10.30.0.4, 서버 10.10.2.124, DB petclinic 확인.
- 인증은 기존 petclinic/prod/db/app Secret의 petclinic_app으로 조회 검증. 비밀번호 출력·새 Secret 생성 없음.
- 양쪽 기존 9개 업무 테이블의 건수는 일치하지만 owners 전체 행 해시는 불일치. 최종 복제 대조 성공으로 보고하지 않음.
- 실제 RDS SG 조회를 새 network 함수로 검사: VM 허용 유지, EKS/Proxy 업무 규칙 2개 존재 확인.
- Azure 구독 활성·워커 1 유지. 관리자 인증의 실제 차단/구독 중단/운영 WAS 재기동/쓰기 전환은 실행하지 않음.
- 숨김 입력·SSH 표준입력 비밀값 전달·키 0600·관리자 보호·SG 우회 차단 등 단위 검증 20개 통과.
- 관리자 petclinic 비밀번호는 확보하지 않았으므로 해당 인증의 실제 운영 변경 권한 검증은 수행하지 않음. 운영자가 숨김 입력 후 통제 리허설에서 확인해야 함.
