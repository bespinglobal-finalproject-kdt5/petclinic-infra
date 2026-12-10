# AWS 대시보드 3 — WAS·ALB Controller·Kubernetes 이벤트 로그

**첫 화면은 열리는데 보호자 조회가 실패하면 WAS 오류를, 배포 뒤 진료 요청이 전달되지 않으면 ALB Controller 기록을 찾기 위해 추가합니다.** 이미 실행 중인 Alloy와 Loki를 사용합니다. 에이전트 설치나 Kubernetes 배포를 변경하지 않습니다.

- 파일: [aws-eks-logs.json](aws-eks-logs.json)
- 제목: `PetClinic AWS · WAS와 EKS 오류 로그`
- UID: `petclinic-aws-eks-logs`
- 로그 패널: 5개 / 노란색 원본 항목 3개(오류 필터와 전체 로그를 각각 표시)

## 무엇을 보고 왜 보나요?

| 패널 | 병원에서 생길 수 있는 상황 | 해석 |
|---|---|---|
| WAS 오류·예외 | 보호자 조회·진료 저장이 실패 | ERROR/FATAL/EXCEPTION 단어를 대소문자 구분 없이 검색 |
| WAS 최근 로그 | 오류 앞뒤에서 어떤 작업이 있었는지 확인 | petclinic 네임스페이스 전체 로그. 오류 단어가 없는 실패도 조사 |
| ALB Controller 오류 | WAS 파드를 새로 배포했지만 ALB 대상 갱신이 실패 | error/failed/failure 문자열 검색. AWS ALB 접근 로그와 다른 자료 |
| ALB Controller 최근 로그 | Controller가 무엇을 처리했는지 또는 수신이 계속되는지 확인 | 해당 컨테이너 로그 전체 |
| Kubernetes Warning 이벤트 | 파드 스케줄링·이미지 가져오기 등의 문제 조사 | 수집 설정은 있지만 최근 수신 미확인. 별도 검증 필요 |

## 변경 전 → 후

```diff
- Loki에는 WAS·Controller 로그가 있으나 운영 대시보드에 전용 패널 없음
+ 기존 Loki 데이터 소스를 선택해 오류와 주변 로그를 같은 화면에서 확인
+ 로그별 최대 200줄, 최신 순서로 표시
+ 자동 새로고침은 꺼 두고 필요한 시간 범위만 조회
```

예를 들어 다음 쿼리는 로그 내용 전체를 수정하거나 새로 수집하는 코드가 아닙니다. **이미 Loki에 저장된 로그 중 어떤 것을 보여줄지** 정합니다.

```logql
{namespace="$namespace"} |~ "(?i)(error|fatal|exception)"
```

오류 단어만으로 장애를 확정하지 않도록 옆에 전체 로그 패널을 둡니다. 쿼리는 원문 로그를 표시하므로 Grafana 폴더·Loki 데이터 소스의 접근 범위는 현재 관제 권한을 사용합니다. 진료 정보가 포함된 원문을 PR·Slack에 그대로 복사하지 않습니다.

## 이벤트 패널이 비어 있으면 무엇을 하나요?

2026-12-10 실제 Alloy ConfigMap에 `loki.source.kubernetes_events`, `job_name = "eks-events"`와 Warning 처리 구성이 있었습니다. 하지만 Loki의 최근 24시간 `job="eks-events"` 결과는 없었습니다. **설정 있음과 실제 수신 성공은 다릅니다.**

1. Kubernetes 담당자가 해당 시간대에 실제 Warning 이벤트가 있었는지 확인합니다.
2. Alloy의 이벤트 조회 권한, 실행 상태와 로그 전송 오류를 확인합니다.
3. 합의된 시험 환경에서 안전한 이벤트로 수신을 확인합니다. 운영 파드를 무작정 중단해 시험하지 않습니다.
4. 기록이 확인되면 이 패널의 해당 시간 구간을 확인합니다. 빈 결과를 강제로 0으로 만들지 않습니다.

이 패널을 이번 PR에 넣는 것은 수신 검증 위치를 제공하기 위해서입니다. 이벤트 파이프라인 검증 완료를 의미하지 않습니다. WAS P95·5xx와 HPA는 이미 운영 패널이 있어서 중복 추가하지 않습니다.

## 확인 결과와 남은 일

- 실제 EKS에서 Alloy Pod 4개와 kube-state-metrics 실행을 확인했습니다.
- 실제 Loki에서 WAS 로그·ERROR 문자열과 ALB Controller 로그의 최근 수신을 확인했습니다.
- 로컬 Grafana **11.4.0**에서 새 UID로 JSON 등록·재조회 성공, 5개 패널 유지 확인.
- 이 JSON의 LogQL을 운영 Loki에서 읽기 전용 조회로 검증(아래 검증 기록 참고). 로그 원문은 검증 출력에 기록하지 않습니다.
- 운영 Grafana UI에서 가져온 뒤 Loki 데이터 소스와 namespace 값을 선택하고 조회 결과를 확인해야 합니다.

[Grafana Loki 공식 로그 쿼리](https://grafana.com/docs/loki/latest/query/log_queries/)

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

JSON의 다섯 LogQL 쿼리를 실제 Loki에 최근 24시간·최대 1줄로 요청했습니다. 모두 `status=success`였으며 로그 원문은 검증 출력에 남기지 않았습니다.

| 조회 | 반환된 스트림 수(최대 1줄 조회) | 해석 |
|---|---:|---|
| WAS 오류·예외 | 1 | 오류 검색 결과 있음 |
| WAS 전체 | 1 | 최근 로그 있음 |
| Controller 오류 필터 | 0 | 해당 단어의 최근 결과 없음 |
| Controller 전체 | 1 | 최근 로그 있음 |
| Kubernetes Warning 이벤트 | 0 | 수신 성공 미확인, 담당자 확인 필요 |

스트림 수는 전체 로그 건수가 아닙니다. Controller 전체 로그가 수신돼도 모든 종류의 오류를 문자열 필터가 찾아준다는 보장은 없습니다.
