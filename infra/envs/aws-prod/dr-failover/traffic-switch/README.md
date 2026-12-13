# 앱 기동 이후 검증·사용자 트래픽 전환

## 팀원 PDF 원본과의 대응

기준 문서: **Azure DR Failover 담당자 런북 · Git Bash** (첨부 PDF, 12페이지).
팀원 원본 VM·Gateway ZIP과 VM 기동 코드는 수정하지 않는다. PDF의 Bash·CLI 동작을 Lambda에서 실행할 수 있도록 Lambda에서 지원하는 Python SDK·HTTPS 호출로 연결한 추가 기능이다. 원본 파일을 보관하는 대신 원본의 대상·조회 경로·검증 조건·DNS 변경 배치를 그대로 재사용한다. 기존 운영 DNS는 승인 전 변경하지 않는다.

| PDF 위치 | 원본 코드·기준 | 추가 Python 연결 |
|---|---|---|
| p.4~5, Step 4 | 02-test-azure-gateway.sh: Backend 10.30.0.4 Healthy, HTTPS 화면 200, /readyz UP, /petclinic/api/vets 배열 조회 | traffic_switch.py: gateway_check·https_checks |
| p.5~6, Step 5 | 03-prepare-dns-switch.sh: DELETE 원본 전체 + CREATE Azure A, TTL 60 (현재 DNS 재조회·백업 대조는 사용자 요청으로 제외) | traffic_switch.py: plan_dns |
| p.11, Step 6 | SWITCH 수동 승인 → change-resource-record-sets → INSYNC 대기 | 같은 Lambda의 Route53TrafficApproval → change_dns·traffic_poll_dns |
| p.6~7, p.12, Step 7 | 현재 Route 53 값·공개 DNS·HTTPS 200·실제 연결 IP·readiness 확인 | traffic_switch.py: external_check |

추가한 연결은 같은 실행의 DB·앱 완료 증거 읽기, callback 승인, 변경안 해시 검증, ARM 비동기 조회 대기, 제한 시간 관리다. 공개 DNS 조회는 nslookup 1.1.1.1 대신 같은 Cloudflare 공개 리졸버의 DoH를 사용한다. AAAA가 AWS로 남지 않는지도 추가 확인한다.

## 운영자 실행 순서

1. 기존 통합 흐름에서 앱 기동 승인을 하면 Web·WAS가 기동된다.
2. 자동 Backend health·HTTPS·readiness·API GET 조회가 성공해야 DNS 변경안을 만든다. API POST/INSERT 테스트는 없다.
3. Step Functions `Route53TrafficPlan` 출력 또는 `Route53TrafficApproval` 입력에서 `dns.change_batch`를 확인한다. 삭제 대상이 최초 백업의 A·AAAA인지, 새 A가 Azure IP·TTL 60인지 확인한다.
4. 같은 `petclinic-dr-failover-start` Lambda에서 승인한다. 처음 받은 통합 실행 ARN을 계속 사용한다.

```json
{
  "action": "Route53TrafficApproval",
  "execution_arn": "처음 받은 통합 실행 ARN",
  "decision": "ok",
  "plan_sha256": "현재 dns.sha256 값"
}
```

`inspect`로 현재 변경안·서비스·DB 인계 요약을 조회할 수 있다. `no`면 실패 종료하며 DNS는 변경하지 않는다. DNS 승인 단계는 Task 하나이고 별도 승인 Choice는 없다.

승인 후에는 최초 백업으로 재생성한 배치가 승인한 변경안과 같은지 확인하고 HTTPS GET을 재확인한다. 현재 DNS를 재조회하거나 백업과 대조하지 않는다. 기존 A·AAAA 전체 DELETE와 Azure A CREATE를 한 배치로 요청한다. 변경 ID로 INSYNC를 기다린 뒤 공개 A가 Azure IP이고 AAAA가 없으며 실제 HTTPS 연결도 Azure인지 확인한다. 완료 후 통합 실행의 Done으로 끝난다.

## 실패와 보존

- DNS 승인 전 자동 서비스 검증 실패: 전환 보류.
- 현재 DNS가 최초 백업과 달라졌는지 사전에 확인하지 않는다. 최초 백업의 DELETE가 현재 값과 맞지 않으면 Route 53에서 배치를 거부할 수 있으며, 이 경우 실패 종료하고 임의로 덮어쓰지 않는다.
- DNS 변경 Task는 자동 Retry를 설정하지 않고 SDK 쓰기 재시도도 끈다. 결과가 불명확하면 무조건 다시 실행하지 말고 실행 이력·변경 ID·현재 레코드를 확인한다.
- DNS 변경 후 전파·HTTPS 확인 실패: 자동 원복하지 않는다. 변경 ID와 최초 백업은 실행 이력에 남는다.
- Backend 검증은 최대 15분, DNS 제출 이후 확인은 최대 30분을 기준으로 한다. 승인 대기는 최대 24시간이다.
- 권한은 기존 운영 존·도메인의 A/AAAA DELETE/CREATE로 한정한다. 기존 실행 역할을 재사용하고 별도 Lambda·상태 머신을 만들지 않는다.

## 파일

- [traffic_switch.py](./traffic_switch.py): PDF Step 4~7에 대응하는 실행 코드.
- [workflow.json.tftpl](./workflow.json.tftpl): 앱 완료 후 기존 통합 그래프에 추가되는 상태 정의.
- ../azure-preparation/activation_entry.py: 같은 Lambda의 시작·승인·실행 이력 연결.
- ../azure-preparation/main.tf: 통합 그래프·패키지·IAM 연결.

배포·실제 DNS 변경은 별도다. 로컬 모의 테스트는 운영 AWS·Azure를 호출하지 않는다.

권한 정적 분석 명령(현재 환경은 uvx·pip 미설치로 실행하지 못해 기존 정책과 공식 Service Authorization Reference를 대조함):

```bash
uvx iam-policy-autopilot@latest generate-policies /home/mansu/Project/petclinic/petclinic-infra/infra/envs/aws-prod/dr-failover/azure-preparation/activation_entry.py /home/mansu/Project/petclinic/petclinic-infra/infra/envs/aws-prod/dr-failover/route53-backup/route53_backup.py /home/mansu/Project/petclinic/petclinic-infra/infra/envs/aws-prod/dr-failover/traffic-switch/traffic_switch.py --region us-east-1 --account 723926525504 --service-hints route53 states --tf-dir /home/mansu/Project/petclinic/petclinic-infra/infra/envs/aws-prod --pretty
```

실행 환경의 DNS 해석·캐시는 검사하지 않는다. 전환 후 공개 DNS A·AAAA를 확인하고 승인된 Azure IP에 도메인 SNI·인증서 검증을 유지한 HTTPS로 직접 연결한다.
