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
