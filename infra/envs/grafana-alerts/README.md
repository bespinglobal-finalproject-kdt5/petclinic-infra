# WAS와 Grafana 경보 적용 전 확인

AWS 서비스 plan과 별개로 실행한다. Grafana 11.4 서버에 접근 가능한 위치에서 서비스 계정 토큰은 GRAFANA_AUTH, 접속 주소는 GRAFANA_URL로 전달한다. Prometheus 데이터 소스 UID, 활성 배포·HPA 이름과 EKS 노드 수집 job은 Grafana Explore와 Kubernetes에서 확인한다. 관제 서버와 Kubernetes 노드의 job을 구분한다. 예전 색상을 감시하면 정상인 서비스를 장애로 보고하므로 색상 전환 시 변경한다.

Slack의 승인된 Incoming Webhook을 TF_VAR_slack_webhook 환경 변수로 전달한다. Amazon Q 채널 승인과는 별도다. Webhook 값이 Grafana 전용 state 및 저장한 plan에 남을 수 있다. 해당 경로의 읽기 권한은 관제 배포 담당자로 제한한다. 서비스 tfvars나 Git에 넣지 않는다. 기존 연락처·전역 알림 정책을 교체하지 않는다. Grafana의 규칙별 수신처 기능이 활성인지 확인한다.

```bash
cd infra/envs/grafana-alerts
terraform init -lockfile=readonly -backend-config="bucket=petclinic-prod-tfstate-seoul" -backend-config="region=ap-northeast-2"
terraform plan -lock-timeout=2m
```

가용 파드와 연결 풀은 활성 WAS로 제한한다. 먼저 Explore에서 8개 규칙에 해당하는 지표가 들어오는지 확인한다. 노드 CPU·메모리는 EKS 노드 exporter가 필요하고 Grafana 루트 디스크는 별도의 호스트 지표가 필요하다. 호스트 exporter를 공개하지 말고 관제 내부에서만 수집한다. 루트 마운트의 값과 실제 `df -h /`가 일치해야 한다. 기존 Grafana 서버의 설치 스크립트를 바꾸거나 서버를 교체하지 않는다. 수집 미준비 상태의 NoData는 정상이나 수신 검증 완료로 간주하지 않는다.

실행 단위를 destroy하면 이 폴더의 규칙과 수신처를 삭제한다. EC2·DB·기존 대시보드는 이 state에 없다.

### Grafana 호스트 디스크 수집 준비

`collector/compose.host-metrics.yml`은 노드 exporter를 기존 관제 Compose 네트워크에 추가하는 파일이다. `collector/prometheus-job.yml`의 job 하나를 기존 Prometheus의 scrape_configs에 병합한다. 운영 담당자가 실제 Compose 구성과 함께 검토해서 반영하고 Prometheus 설정을 다시 읽힌다. 기존 파일 전체를 예시로 덮지 않는다. 적용 후 Explore에서 `node_filesystem_avail_bytes{job="petclinic-grafana-host",mountpoint="/"}`를 조회한다. 신규 Grafana용 state와 Slack Webhook 준비 전에는 AWS 서비스 경보만 독립적으로 검토할 수 있다.

## 수집 확인 후 필요한 규칙만 켜기

처음에는 `enabled_rule_names = []`이므로 규칙 그룹을 만들지 않는다. 폴더와 Slack 수신처는 별도로 생성 대상이며, AWS 서비스 plan만 실행하면 이 Grafana 폴더의 자원은 적용되지 않는다.

1. Kubernetes 담당자가 활성 Deployment·HPA와 kube-state-metrics 수집을 확인한다.
2. 관제 담당자가 Grafana Explore에서 `main.tf`의 해당 PromQL을 실행한다. 실제 파드·노드 라벨이 맞고 숫자가 나오는지 확인한다. 빈 결과는 0이 아니다.
3. 확인한 규칙만 개인 입력 파일에 지정한다. 예를 들어 파드 지표만 준비됐다면 다음처럼 지정한다.

```hcl
enabled_rule_names = ["was-ready", "was-restarts"]
# 연결 풀·노드·Grafana 디스크는 각 수집 준비 후에 이름을 추가한다.
```

4. Grafana 전용 plan에서 선택한 규칙과 별도 수신처만 생성되는지 확인한 뒤 담당자가 적용한다. 이번 PR 작업에서는 적용하지 않았다.

**가용 수 계산 전 → 후:** `현재 가용 수 < 2`에서 `Deployment가 원하는 수 - 실제 가용 수 > 0`으로 바꿨다. HPA가 3개를 요구하는데 2개만 살아 있는 상황도 감지한다. 배포 중 일시적인 감소는 2분 대기 후 경보로 평가한다. Blue/Green 전환 때 감시할 이름은 함께 갱신해야 한다.

**연결 풀:** 현재 Kubernetes Alloy는 WAS 수집을 petclinic 네임스페이스로 제한하고 app·pod 라벨을 붙인다. 이 실제 라벨로 활성 Deployment의 연결 풀을 선택한다. WAS 지표에 없는 namespace 라벨을 요구하지 않는다. 다른 네임스페이스에서도 수집할 경우 담당자가 라벨·쿼리를 함께 구분해야 한다. 이번 PR이 exporter 설치나 Alloy 전체 설정까지 자동 반영하는 것은 아니다.
