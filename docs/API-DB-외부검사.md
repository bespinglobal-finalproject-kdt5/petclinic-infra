# 화면이 정상이어도 DB 조회 장애를 알리는 외부 검사

## 병원에서 어떤 문제를 찾나요?

접수 직원이 사이트를 열면 메뉴와 로고는 보이는데 보호자를 검색하면 오류가 날 수 있습니다. 정적 화면은 S3·CloudFront가 제공하고 보호자 데이터는 EKS의 WAS가 DB에서 읽습니다. 기존 `/petclinic/` 화면 검사만으로는 DB까지 확인하지 못합니다.

이번 변경은 **화면 검사와 별도로 `/petclinic/api/health/database`를 검사**합니다. [APP PR #18](https://github.com/bespinglobal-finalproject-kdt5/petclinic-app/pull/18)의 API는 실제 `owners` 테이블을 조회하고, 성공할 때만 `PETCLINIC_DB_OK`라는 짧은 문구를 반환합니다. 이름·전화번호·진료 기록·비밀번호는 반환하지 않습니다. 등록된 보호자가 0명이어도 조회 자체가 가능하면 정상입니다.

## 어디서 어떻게 확인하나요?

1. Route 53의 여러 외부 검사 위치가 사용자가 접속하는 도메인으로 HTTPS 요청을 보냅니다.
2. CloudFront의 기존 `/petclinic/api/*` 규칙이 내부 ALB로 보냅니다. 이 경로의 응답 캐시는 비활성화되어 있습니다.
3. Kubernetes `HTTPRoute`가 기존 활성 WAS Service로 전달합니다. 확인한 main은 `was-blue:9966`, 가중치 100입니다.
4. WAS가 기존 ConfigMap·Secret의 DB 설정과 기존 연결 풀로 `SELECT 1 FROM owners LIMIT 1`을 실행합니다. 실제 테이블 조회 여부만 검사하며 고객 데이터를 꺼내지 않습니다.
5. 성공은 200 + `PETCLINIC_DB_OK`, 실패는 503 + `PETCLINIC_DB_UNAVAILABLE`입니다. API 자체가 도달 불가능하거나 시간 초과인 경우도 외부 검사 실패입니다.
6. Route 53의 `HealthCheckStatus`를 **버지니아 북부(us-east-1)의 CloudWatch**가 평가합니다. 경보가 발생하면 그 리전 SNS → Amazon Q → 기존 Slack 채널로 전달합니다. 복구 시에도 OK 알림을 연결합니다.

서울의 WAS가 고장 나더라도 버지니아 알림 경로가 정상이라면 실패를 알릴 수 있도록 한 구조입니다. AWS·SNS·Amazon Q·Slack의 가용성까지 무조건 보장한다는 뜻은 아닙니다. 서울 내부 CPU·DB 상세 지표가 끊기면 이 외부 경보만으로 정확한 원인을 확정할 수 없습니다.

## 코드 전·후

`infra/envs/aws-prod/existing-prod.auto.tfvars`에서 기존 검사 목록에 API 하나를 더합니다.

```diff
-external_checks = { web = { path = "/petclinic/", marker = "SpringPetclinicAngular" } }
+external_checks = {
+  web = { path = "/petclinic/", marker = "SpringPetclinicAngular" }
+  api = { path = "/petclinic/api/health/database", marker = "PETCLINIC_DB_OK" }
+}
```

이미 #153에서 만든 모듈의 `for_each`를 사용하므로 새 모듈·Lambda·검사용 EC2는 필요하지 않습니다. 정상 문구까지 검사하는 이유는 잘못된 경로가 HTML을 200으로 반환하는 경우를 정상 API로 오인하지 않기 위해서입니다. Route 53의 문자열 검사는 응답 앞 5,120바이트 안을 검사하므로 응답은 짧은 고정 문구로 만듭니다. [AWS 설명](https://docs.aws.amazon.com/Route53/latest/DeveloperGuide/dns-failover-determining-health-of-endpoints.html)

`monitoring/outer-alarms.tf`의 API 경보 설명도 “화면이 열려도 보호자 조회가 안 될 수 있음, CloudFront·ALB·활성 WAS·DB 경로 확인 필요”로 구체화했습니다. 외부 경보 실패를 DB 자체 장애로 단정하지 않습니다.

## 얼마나 실패해야 알리나요?

- 각 검사 위치의 요청 간격은 30초, 실패 판정 기준은 3회입니다. 여러 위치의 결과를 Route 53이 모으므로 전체 요청이 30초당 1개인 것은 아닙니다.
- CloudWatch는 `HealthCheckStatus < 1`을 60초 구간 2개로 평가합니다. 경보 이름은 `petclinic-prod-public-api`입니다.
- 감지·집계·전달 시간이 있으므로 정확히 90초 또는 정확히 2분 뒤에 알림이 온다고 보장하지 않습니다.
- 지표 누락은 `missing`으로 다룹니다. 데이터가 없다는 사실을 DB 장애로 확정하지 않습니다. 검사·알림 경로 자체의 동작도 운영 중 확인해야 합니다.
- HTTP 검사 비용과 CloudWatch 경보 비용이 추가됩니다. 여러 검사 위치의 트래픽이 기존 WAS DB 연결 풀을 사용합니다. SQL은 최대 한 행만 조회합니다.

## Kubernetes 코드는 왜 수정하지 않나요?

확인한 APP main은 `330a02124df7ae969e52644d95e3de9fb896180e`, Kubernetes main은 `16755b8073f1932bfd7ddcdd3b143c6b959017d3`입니다.

- [Gateway](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/16755b8073f1932bfd7ddcdd3b143c6b959017d3/networking/internal/gateway.yaml)의 `/petclinic/api` 하위 경로에 새 API가 들어갑니다. 이미 존재하는 ALB·Service 경로를 사용합니다.
- [Blue Deployment](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/16755b8073f1932bfd7ddcdd3b143c6b959017d3/apps/was/deployment-blue.yaml)의 context path는 `/petclinic/`, 포트는 9966입니다.
- 내부 readiness에는 DB가 포함됩니다. DB가 끊기면 Pod가 준비되지 않은 것으로 처리되어 API의 503 대신 ALB 오류가 반환될 수도 있습니다. 외부 검사는 이때도 실패합니다.
- liveness는 기존 생존 검사 그대로 둡니다. 외부 DB 검사 API를 liveness에 연결해 DB 장애 때 WAS를 반복 재시작시키지 않습니다.
- 이미지 digest는 고정되어 있으므로 새 API가 포함된 이미지의 배포는 WAS/CD 담당자의 후속 작업입니다. 이후 Green으로 전환한다면 Green에도 새 API가 있어야 합니다.

## 적용 순서

1. 앞선 모니터링 PR #149~#153을 순서대로 검토합니다. 이 PR은 #153 브랜치를 기준으로 한 후속 Draft입니다. 앞선 PR 병합 뒤 기준을 main으로 바꾸어 CI와 plan을 다시 확인합니다.
2. APP #18을 검토한 뒤 새 WAS 이미지를 만들고, WAS/CD 담당자가 활성 Kubernetes Deployment에 반영합니다.
3. 인프라 담당자가 아래 외부 주소에서 200·정상 문구·캐시 미사용을 확인합니다. 현재 PR 작성만으로 이 API가 운영에 생긴 것은 아닙니다.

```bash
curl --silent --show-error --max-time 10 -D - \
  https://mission-critical.site/petclinic/api/health/database
# 200, Cache-Control: no-store, 본문 PETCLINIC_DB_OK 확인
# HTML·로그인 화면·404는 정상 확인으로 인정하지 않는다.
```

4. 정상 응답을 확인한 뒤 PROD 입력에 `api_external_check_ready = true`를 추가하고 plan합니다. 기본 false에서는 API 검사·경보를 만들지 않습니다. true에서 Route 53 검사와 경보 2개가 추가되는지 확인한 다음 적용합니다. API가 없는 상태에서 켜면 404 경보가 발생합니다.

```hcl
# 새 WAS 이미지 배포와 외부 정상 응답을 먼저 확인한다.
api_external_check_ready = true
```
5. 테스트용 환경에서 실패·복구 응답과 알림을 확인합니다. 실제 PROD DB 중단이나 Slack 시험 발송은 별도로 진행하며 이번 PR 작성 중에는 실행하지 않았습니다.

이번 코드에는 DNS 장애 조치, Azure 전환, DB 변경이 없습니다. `destroy`하면 이번 검사와 경보가 삭제됩니다. 재구축 시 검사 ID는 새로 만들어지고 경보는 그 ID를 참조합니다. 다른 환경에서는 그 환경의 도메인과 `external_checks` 입력을 사용하되 같은 API를 먼저 배포해야 합니다.

## 실제 검증 결과

Terraform 1.12.2, PROD 계정 723926525504, 서비스 state `s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate`, 공유 S3 tfvars를 사용해 BJS_final 자격 증명으로 일반 plan만 실행했습니다.

| 비교 | 추가 | 변경 | 삭제 |
|---|---:|---:|---:|
| 기준 #153 | 55 | 4 | 0 |
| 이번 API 검사 추가 | 57 | 4 | 0 |
| 이번 PR의 차이 | 2 | 0 | 0 |

두 plan을 비교하면 아래 두 자원만 추가되며 공통 자원의 계획값은 동일합니다.

- `module.monitoring.aws_route53_health_check.external["api"]`
- `module.monitoring.aws_cloudwatch_metric_alarm.service["public-api"]`

**기존 변경 4개는 CloudFront 함수, EKS 시작 템플릿, EKS 노드 그룹, RDS Proxy입니다.** 이번 API 검사로 생긴 변경은 아닙니다. 특히 노드 교체 가능성이 있어 위 전체 plan을 그대로 apply해도 된다는 뜻은 아닙니다.

- Terraform fmt, AWS validate, TFLint 통과.
- Checkov 3.4.14는 통과 833, 실패 116, 파싱 오류 1. #153과 실패 규칙·파일이 동일합니다. 기존 Grafana 규칙 파일의 `for` 속성 파싱 오류도 남아 있어 전체 보안 검사 통과라고 표시하지 않습니다.
- Kubernetes 변경 없이 기존 검사 명령으로 YAML 25개 검증 통과.
- APP에서 테스트 4개와 JAR 빌드 통과. 로컬 PostgreSQL 중단·복구로 200 → 503 → 200 확인.
- 운영 apply·destroy·이미지 배포·Slack 발송은 하지 않았습니다. 외부 도메인의 신규 API와 실제 경보 수신은 배포 후 확인할 사항입니다.

## 2026-12-10 재검토

초안은 API 경로를 PROD 검사 목록에 넣는 즉시 검사 2개를 만들었다. 이제 `api_external_check_ready` 기본 false에서는 만들지 않는다. 최신 검증 결과는 PR 본문에 기록하며, 위 최초 작성 시점의 숫자는 이번 변경의 최신 plan으로 사용하지 않는다.

APP #18은 공개 검사 요청이 겹칠 때 진료용 DB 연결 풀을 과도하게 기다리지 않도록 프로세스당 검사 1개로 제한한다. 검사 실패는 DB 자체 장애뿐 아니라 API 접근 실패·연결 대기·검사 중첩도 포함한다. 이 경보로 자동 DR을 실행하지 않는다.
