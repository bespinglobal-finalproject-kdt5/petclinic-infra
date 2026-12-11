# AWS → Azure DB Failover 실습 초안

이 문서는 PostgreSQL 16 논리 복제 환경의 **수동 승인형 DB 전환**을 위한 시작점이다. Terraform으로 서버를 생성하는 작업과 실행 중 DB를 전환하는 작업은 다르다. 이 초안과 SQL을 추가해도 운영 환경에는 아무 변화가 없다.

현재 알려진 구성은 AWS `petclinic-db` → Azure `sample-kc-dev-db-1`의 `petclinic` DB, Azure 구독 `petclinic_sub`다. 실행 전 실제 환경을 다시 확인한다. 아래 SQL은 아직 실제 DB에서 실행 검증하지 않았다.

## 범위

- 포함: 접속 대상 확인, 복제 정보 기록, 기존 구독 중지, 알려진 7개 IDENTITY 시퀀스의 보정 계획 생성.
- 제외: AWS 쓰기 격리 자동화, VM 시작, Azure 앱 시작, DNS/트래픽 변경, 실제 장애의 손실 승인, Azure → AWS Failback.
- 구독·슬롯을 DROP하지 않는다. Failover 이후 기존 정방향 구독을 무심코 ENABLE하지 않는다.
- Proxy 전환과 독립적으로 실습한다. 복제에는 Proxy가 아니라 DB 직접 endpoint를 사용한다.

## 실행 위치와 인증

- AWS SQL: 기존 관리 EC2에서 AWS RDS에 관리자 계정으로 접속한 psql.
- Azure SQL: Azure DB에 연결 가능한 VM에서 Azure PostgreSQL에 관리자/구독 소유자로 접속한 psql.
- 저장소의 SQL 파일을 실행 호스트에도 전달해야 한다. 로컬 파일은 VM에 자동 복사되지 않는다.
- 비밀번호는 명령행·SQL 파일에 적지 않고 `psql -W`의 숨김 입력 또는 팀의 보안 전달 방식을 사용한다. 연결은 팀의 인증서 검증 설정을 따른다.
- `\conninfo`로 실제 서버·사용자·DB를 먼저 확인한다. 데이터베이스 이름은 `petclinic`, DB 사용자는 별도 개념이다.

## 시나리오 A — 계획된 전환 실습

1. 담당자·시작 시각·테스트 데이터 표식·허용 RTO/RPO를 정한다. 양쪽 스키마와 앱 버전을 대조하고 미완료 DDL 배포가 없어야 한다.
2. 양쪽 psql에서 [00-status.sql](../../sql/dr/00-status.sql)을 실행해 상태를 기록한다. conninfo 원문이나 인증정보는 기록하지 않는다.
3. AWS의 **모든 쓰기 주체**를 차단하고 기존 쓰기 트랜잭션 종료를 확인한다. DNS 전환만으로 쓰기 차단을 대신하지 않는다. WAS Blue/Green, 관리 도구, 배치, 다른 자격증명 사용자를 포함한다. 실제 격리 방법은 서비스/네트워크 담당자와 확정해야 한다.
4. AWS 최종 업무 변경이 Azure에 반영됐음을 확인한다. 최종 테스트 표식, 필요한 테이블 비교, 복제 오류와 지연을 함께 확인한다. `streaming`, 테이블 수 또는 LSN 한 번 조회만으로 최종 데이터 일치를 증명했다고 보지 않는다. 최종 변경 표식의 기록·수신을 자동 판정하는 코드는 아직 없다.
5. Azure 앱은 아직 중지/쓰기 차단 상태로 유지한다. AWS에서 발급·예약된 시퀀스 범위도 기록한다. 양쪽의 기존 DB 세션/시퀀스 캐시가 전환 이후 쓰기에 재사용되지 않도록 처리한다.
6. 위 조건을 담당자가 확인한 뒤 **Azure psql에서** 구독을 중지한다.

   ```psql
   \set aws_writes_fenced true
   \set azure_writes_blocked true
   \set replication_verified true
   \i 01-pause-subscription.sql
   ```

   이 변수는 격리나 검증을 수행하는 기능이 아니라 **완료 확인에 대한 수동 선언**이다. 실제 작업 없이 true로 설정하지 않는다. 스크립트 출력의 `subenabled=false`, `workers=0`을 확인한다. 작업자가 남아 있으면 더 진행하지 말고 다시 조회한다.

7. Azure의 7개 시퀀스 보정 계획을 생성한다.

   ```psql
   \i 02-plan-sequences.sql
   ```

   이 SQL은 `setval`을 실행하지 않고 실행할 명령만 출력한다. 증가 폭 1, CACHE 1, 비순환, 확인된 테이블별 IDENTITY라는 제한을 검증한다. 빈 테이블은 자동 초기화하지 않는다. 기존 Azure 시퀀스 값을 낮추지 않는다.
8. 출력한 계획과 AWS의 발급/예약 상한을 대조한다. 출력은 Azure의 행 MAX(id)와 시퀀스 상태만 고려하므로 **AWS에서 미반영·예약한 번호 상한까지 보장하지 않는다.** 상한이 더 크면 담당자가 보정한다. 다른 증가 규칙/공유 시퀀스/캐시가 있으면 이 초안을 사용하지 않고 따로 설계한다.
9. AWS 격리, Azure 구독 중지·작업자 종료, Azure 앱 쓰기 차단이 유지되는 동안 검토한 명령만 Azure에서 적용한다. 전후 결과를 보관한다. `setval`은 ROLLBACK으로 되돌아가지 않으므로 일괄 적용 실패 시 각 시퀀스 상태를 다시 확인한다.
10. Azure 앱을 준비하고 readiness·기존 데이터 조회·신규 등록·수정·삭제와 ID 충돌 여부를 확인한 후 트래픽 담당자가 전환한다. 데이터 쓰기 실습은 승인된 표식 데이터만 사용한다.
11. AWS 앱의 자동 재기동/재배포로 쓰기가 재개되지 않도록 격리를 유지한다. Azure가 쓰기 원본이 된 뒤의 복귀는 별도 Failback 절차로 수행한다. 단순 DNS 복귀나 기존 구독 재개를 하지 않는다.

## 시나리오 B — AWS 리전/DB에 접근 불가

계획 전환의 3~5단계를 정상적으로 검증할 수 없을 수 있다. 최종 데이터 유실과 시퀀스 발급 범위를 확인할 수 없다는 점을 사고 기록에 남긴다. 남아 있는 AWS 쓰기 가능성과 격리 증거, 마지막 수신 시각·업무 표식·복제 오류, 허용 손실에 대한 담당자 결정을 먼저 확정한다. 시간 초과만으로 자동 Azure 쓰기 개방을 하지 않는다.

이 초안은 AWS 장애 시 펜싱 성공이나 RPO=0을 보장하는 자동화가 아니다. 완전 장애 자동화를 붙이기 전에 장애 유형별 판단·격리·손실 승인 계약이 필요하다.

## 추가 구현에 필요한 팀 정보

| 담당 | 확정할 내용 |
| --- | --- |
| 장애 판단 | 시연할 장애 3종류, 전환 승인자, RTO/RPO |
| AWS WAS/운영 | 쓰기 차단/재개 명령, 배치·관리 접속 포함 범위, 자동복구 억제 |
| DB | 최종 변경 표식 방식, 양쪽 권한/스키마, 시퀀스 상한, 검증 쿼리 |
| Azure 앱 | VM·컨테이너 시작 순서, DB 자격증명 독립 확보, readiness·CRUD 테스트 |
| 트래픽 | 실제 전환/복귀 레코드·대상, 헬스체크·TTL, 이전 경로 차단 |
| 파이프라인 | 사설 DB에 도달하는 실행 호스트, 인증·기록·재시도·동시 실행 잠금 |

현재 [Azure Terraform](../../infra/envs/azure-dr/database.tf)은 서버·논리 WAL 설정을 관리하며 위 실행 중 전환 절차를 실행하지 않는다. 이 초안에서는 기존 인프라 코드를 수정하지 않았다.

## 근거

- [PostgreSQL 16 논리 복제의 DDL·시퀀스 제한](https://www.postgresql.org/docs/16/logical-replication-restrictions.html)
- [ALTER SUBSCRIPTION](https://www.postgresql.org/docs/16/sql-altersubscription.html)
- [시퀀스 함수와 setval의 비트랜잭션 동작](https://www.postgresql.org/docs/16/functions-sequence.html)
