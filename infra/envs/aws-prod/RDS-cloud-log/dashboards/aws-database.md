# AWS 대시보드 2 — DB 저장장치와 Proxy 연결

**보호자 검색이나 진료 기록 저장이 느릴 때, DB 저장장치가 밀리는지와 Proxy 연결이 늘어나는지를 구분하려고 추가합니다.** 운영에서 수신된 지표를 조회하며 RDS 설정이나 Proxy 동작은 변경하지 않습니다.

- 파일: [aws-database.json](aws-database.json)
- 제목: `PetClinic AWS · DB 저장장치와 연결`
- UID: `petclinic-aws-database`
- 조회 패널: 6개 / 노란색 원본 항목 8개

## 무엇을 보고 왜 보나요?

| 항목 | 병원 상황과 확인 목적 | 통계·단위 |
|---|---|---|
| SwapUsage | 메모리가 부족해 디스크를 메모리처럼 쓰며 느려지는지 확인 | Maximum / bytes |
| ReadLatency·WriteLatency | 보호자 조회와 진료 기록 저장의 디스크 지연 비교 | Average / 초(s) |
| DiskQueueDepth | DB 디스크 작업이 처리되지 못하고 쌓이는지 확인 | Average / 개수 |
| TransactionLogsDiskUsage | WAL 파일이 공간을 차지하는지 확인. 복제 슬롯·여유 공간과 함께 조사 | Maximum / bytes |
| ClientConnections | WAS 등이 Proxy에 맺은 연결 수 | Sum / 60초·개수 |
| DatabaseConnections·MaxDatabaseConnectionsAllowed | Proxy의 DB 연결 수와 허용량 비교 | Sum / 60초·개수 |

WAL 크기 자체가 Azure 복제 지연 시간은 아닙니다. 또한 Proxy가 연결을 재사용하므로 클라이언트 연결 수와 DB 연결 수가 같을 필요는 없습니다.

## 변경 전 → 후와 통계 선택 이유

```diff
- 운영 Grafana에 위 Proxy 전용 패널이 없음
+ DB 저장장치 5개 지표와 수신이 확인된 Proxy 3개 지표를 별도 화면에 표시
+ Proxy 연결 수·허용량은 60초 Sum으로 내부 처리 서버들의 값을 합산
```

기존 `table_rows.tf`의 Proxy 연결 수 안내도 `Sum`입니다. **이번 JSON은 `period = "60"`, `statistic = "Sum"`을 사용합니다.** 하나의 Proxy를 내부 서버 여러 대가 처리할 수 있어 평균을 내면 전체 연결 수가 작게 보일 수 있습니다. 예를 들어 같은 분에 내부 서버 두 대가 각각 10개 연결을 보고하면 Sum은 20개, Average는 10개입니다. 여러 분을 누적하지 않도록 기간은 60초로 고정합니다. DB의 디스크 지연은 기존대로 Average입니다.

초안에서 Proxy까지 Average로 지정한 부분은 리뷰 후 수정했습니다. [AWS 공식 RDS Proxy 통계 설명](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-proxy.monitoring.html)

```json
{
  "namespace": "AWS/RDS",
  "metricName": "DatabaseConnections",
  "statistic": "Sum",
  "period": "60",
  "matchExact": true,
  "dimensions": {"ProxyName": "$proxy"}
}
```

`$db`는 RDS 인스턴스 선택값, `$proxy`는 Proxy 선택값입니다. 둘의 `DatabaseConnections` 지표 이름은 같지만 차원이 다르므로 혼동하지 않습니다. AWS 계정 ID나 현재 자원 ID를 JSON에 고정하지 않았습니다.

## Proxy를 전부 제외한 것이 아닙니다

현재 수신이 확인된 ClientConnections·DatabaseConnections·MaxDatabaseConnectionsAllowed는 포함했습니다. 다음 3개는 `db-proxy`의 최근 메트릭 목록에서 확인되지 않아 보류합니다.

- DatabaseConnectionsBorrowLatency: DB 연결을 빌리는 데 걸린 시간
- DatabaseConnectionsCurrentlyInTransaction: 트랜잭션 처리 중인 연결 수
- DatabaseConnectionsCurrentlySessionPinned: 특정 세션에 묶인 연결 수

필요 없는 지표라는 뜻은 아닙니다. 조회 차원·지원 조건·발행 조건과 실제 트래픽을 확인한 뒤 추가해야 합니다. 지금 빈 패널을 만들고 정상이라고 설명하지 않습니다.

## 확인 결과와 남은 일

- 2026-12-10 PROD에서 위 8개 지표의 수신을 확인했습니다.
- 로컬 Grafana **11.4.0**에서 새 UID로 JSON 등록·재조회 성공, 6개 패널 유지 확인.
- JSON에 정의한 차원·통계 그대로 CloudWatch 조회 검증(아래 검증 기록 참고).
- 운영 반영 때 CloudWatch의 동일 시간대·통계와 그래프를 비교합니다. 기존 대시보드의 CPU·여유 메모리·IOPS·복제 슬롯 패널도 함께 봅니다.

## 이 파일은 어떻게 운영에 반영하나요?

이 저장소는 기존에도 `RDS-cloud-log/petclinic-overview.json`을 Grafana에 가져오는 방식으로 대시보드를 보관했습니다. 이번에도 같은 모듈 안에 별도 JSON을 추가했습니다. **PR 병합이나 AWS 서비스 `terraform apply`만으로 Grafana 화면이 바뀌지는 않습니다.** Terraform 자원·state·tfvars·EC2 설치 스크립트는 변경하지 않습니다.

1. 관제 담당자가 병합된 커밋에서 이 문서와 짝인 JSON 파일을 받습니다. 현재 PR 검토 단계에서는 운영에 가져오지 않습니다.
2. Grafana에 대시보드 생성 권한이 있는 본인 계정으로 접속합니다.
3. **Dashboards → New → Import → Upload dashboard JSON file**에서 파일을 선택합니다.
4. 제목과 UID를 확인하고 운영 폴더를 선택합니다. 기존 `petclinic-overview`나 k6 대시보드를 선택해 덮어쓰지 않습니다. 같은 새 UID가 이미 있으면 누가 관리하는지 확인한 뒤 업데이트 여부를 정합니다.
5. 화면 위 데이터 소스와 대상 자원을 선택합니다. 계정이 다른 데이터 소스를 고르면 같은 이름이어도 다른 환경을 조회할 수 있습니다. 데이터 소스의 계정·리전과 대상 이름을 먼저 확인합니다.
6. 기본 조회 기간은 최근 6시간입니다. **Refresh** 후 빈 패널은 최근 24시간으로 넓히고 **Inspect → Query**에서 오류인지 데이터 부재인지 확인합니다. 빈 값을 0으로 바꾸지 않습니다.
7. 같은 시간 범위의 원본 데이터와 비교한 뒤 팀에 사용을 안내합니다. 새로 만든 패널이 보인다는 것만으로 알람·Slack·DR 전환까지 검증된 것은 아닙니다.

새 대시보드 UID는 환경마다 Grafana 인스턴스가 다르면 그대로 사용할 수 있습니다. 한 Grafana에서 여러 환경 화면을 따로 저장하려면 가져올 때 UID도 환경별로 구분합니다. 각 화면은 현재 데이터 소스를 선택해 읽으며 비밀번호·AWS 키를 JSON에 넣지 않습니다.

## 운영 영향과 되돌리기

- Git 변경: 대시보드 JSON과 설명 문서만 추가합니다. 세 PR은 모두 main 기준이며 서로의 파일을 수정하지 않아 독립적으로 검토·병합할 수 있습니다.
- 운영 반영 시: Grafana에 **새 대시보드 한 개**가 등록됩니다. 기존 서버·DB·로그 수집·Slack 설정은 바꾸지 않습니다.
- 조회 비용: CloudWatch API나 Loki 조회 부하는 화면을 열고 새로고침할 때 추가될 수 있습니다. 필요한 시간 범위로 조회합니다.
- 되돌리기: 이번에 추가한 UID의 대시보드만 삭제합니다. 데이터 소스나 기존 대시보드를 삭제하지 않습니다.
- 재구축: Grafana 데이터 볼륨이 사라졌다면 데이터 소스를 먼저 연결한 뒤 이 JSON을 다시 가져옵니다. Git에 JSON이 있다고 자동 복원되는 것은 아닙니다.
- 실제 운영 `plan`/`apply`는 수행하지 않았습니다. JSON 변경에 대해 AWS 자원 추가·변경·삭제 수를 plan 결과처럼 제시하지 않습니다.

[Grafana 공식 JSON 가져오기](https://grafana.com/docs/grafana/latest/visualizations/dashboards/build-dashboards/import-dashboards/) · [CloudWatch 변수 설정](https://grafana.com/docs/grafana/latest/datasources/aws-cloudwatch/template-variables/)

## 실제 쿼리 검증 기록 — 2026-12-10

운영 자원을 변경하지 않고 조회했습니다. 로컬 Grafana 11.4.0의 JSON 등록 성공과 실제 데이터 조회 성공은 별도로 확인했습니다. 운영 Grafana 화면에 가져와 렌더링하는 단계는 아직 수행하지 않았습니다.

JSON에 지정한 메트릭·차원·통계·60초 간격으로 최근 24시간을 조회했습니다. 각 조회 시점에 따라 데이터 개수는 달라질 수 있습니다.

| 지표 | 통계 | 반환된 데이터 개수 |
|---|---|---:|
| `SwapUsage` | Maximum | 1440 |
| `ReadLatency` | Average | 1440 |
| `WriteLatency` | Average | 1440 |
| `DiskQueueDepth` | Average | 1440 |
| `TransactionLogsDiskUsage` | Maximum | 1440 |
| `ClientConnections` | Sum | 1440 |
| `DatabaseConnections` | Sum | 1440 |
| `MaxDatabaseConnectionsAllowed` | Sum | 1440 |
