# AWS 대시보드 1 — 웹 접속과 가용성

**병원 접수 직원이 “사이트가 안 열려요”라고 했을 때, 요청이 웹 입구까지 왔는지와 WAS로 전달할 정상 대상이 있는지를 한 화면에서 비교하려고 추가합니다.**

기존 운영에서는 이 메트릭을 CloudWatch가 이미 수집하고 있었지만 노션의 노란색 항목에는 전용 Grafana 패널이 없었습니다. 수집기를 다시 설치하지 않고 조회 화면을 추가합니다.

- 파일: [aws-entry.json](aws-entry.json)
- 제목: `PetClinic AWS · 웹 접속과 가용성`
- UID: `petclinic-aws-entry`
- 조회 패널: 9개 / 노란색 원본 항목 10개(정상·비정상 대상은 같은 패널)

## 무엇을 보고 왜 보나요?

| 패널 | 병원 상황과 확인 목적 |
|---|---|
| CloudFront Requests | 접수 시간에 요청이 몰리는지, 웹 입구에 요청 자체가 오는지 봅니다. 1분 합계입니다. |
| CloudFront 4xx | 잘못된 주소나 접근 거부 응답이 늘었는지 봅니다. 서버 장애와 구분합니다. |
| CloudFront 502·503·504 | 원본 연결 오류·이용 불가·응답 시간 초과를 나눠 봅니다. 상태 코드 하나만으로 원인을 확정하지 않습니다. |
| ALB RequestCount | 웹 입구의 요청과 WAS 쪽 ALB 요청량을 비교합니다. 캐시·정적 경로 때문에 두 수치가 같을 필요는 없습니다. |
| 정상·비정상 WAS 대상 | 진료 요청을 받을 대상이 줄어드는지 봅니다. Blue/Green 중 현재 서비스 대상 그룹을 선택해야 합니다. |
| ALB 자체 5xx | WAS가 반환한 오류와 ALB가 만든 오류를 구분합니다. |
| Route 53 HealthCheckStatus | 외부 검사 성공 1/실패 0을 봅니다. 현재 PROD 검사 경로 `/petclinic/`는 화면 확인이며 DB 조회 성공까지 보장하지 않습니다. |

## 변경 전 → 후

```diff
- 위 항목의 전용 운영 패널 없음: CloudWatch 콘솔에서 개별 조회
+ aws-entry.json: 실제 AWS가 발행하는 메트릭을 별도 Grafana 화면에서 비교
+ CloudFront·Route 53 조회 리전은 us-east-1
+ 서비스 ALB 리전은 화면의 region 입력 사용
+ ALB 대상 그룹 목록은 선택한 LoadBalancer로 필터
```

예를 들어 `HealthyHostCount`를 조회할 때는 ALB 이름만으로 부족합니다. **어느 대상 그룹이 정상인지** 확인해야 하므로 두 차원을 함께 넣습니다.

```json
{
  "metricName": "HealthyHostCount",
  "statistic": "Minimum",
  "matchExact": true,
  "dimensions": {"LoadBalancer": "$alb", "TargetGroup": "$target_group"}
}
```

CloudWatch 목록에는 이전 대상 그룹도 남을 수 있습니다. 이 대시보드는 활성 Blue/Green을 자동으로 판별하지 않습니다. Kubernetes 배포 담당자가 현재 HTTPRoute가 보내는 대상 그룹을 알려주고 관제 담당자가 선택합니다. 정상 수는 `Minimum`, 비정상 수는 `Maximum`으로 조회합니다. 요청 수는 `Sum`, 오류 비율은 `Average`로 조회합니다.

## 확인 결과와 남은 일

2026-12-10 PROD 계정에서 위 메트릭의 실제 조회 차원을 확인했습니다. ALB 자체 5xx는 최근 24시간 데이터가 없었습니다. 오류가 발생할 때만 나타날 수 있어 이 경우를 수집 미적용이나 정상 0으로 바꾸지 않습니다.

- 로컬 Grafana **11.4.0**에서 새 UID로 JSON 등록·재조회 성공, 9개 패널 유지 확인.
- 대시보드 JSON의 같은 차원·통계로 CloudWatch 최근 24시간 조회 검증(아래 검증 기록 참고).
- 운영 Grafana 가져오기·화면 렌더링 검증은 담당자 반영 때 수행해야 합니다. 운영 화면을 이번에 변경하지 않았습니다.
- 기존 5xx·캐시·OriginLatency·WAF 패널은 이미 있으므로 중복해서 추가하지 않습니다.
- FunctionExecutionErrors는 실제 오류 시계열 미확인으로 보류합니다. CloudFront/S3 원문 로그 검색은 별도 Athena 범위입니다.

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
| `Requests` | Sum | 245 |
| `4xxErrorRate` | Average | 249 |
| `502ErrorRate` | Average | 249 |
| `503ErrorRate` | Average | 245 |
| `504ErrorRate` | Average | 245 |
| `RequestCount` | Sum | 1439 |
| `HealthyHostCount` | Minimum | 1439 |
| `UnHealthyHostCount` | Maximum | 1439 |
| `HTTPCode_ELB_5XX_Count` | Sum | 0 |
| `HealthCheckStatus` | Minimum | 165 |

`HTTPCode_ELB_5XX_Count`는 조회 성공·데이터 0개입니다. 오류 발생 시 발행되는 지표이므로 빈 결과를 그래프에서 정상 0으로 채우지 않습니다. CloudFront 두 조회는 최초 인증 토큰 발급의 일시적인 요청 제한(429) 후 재조회에 성공했습니다.
