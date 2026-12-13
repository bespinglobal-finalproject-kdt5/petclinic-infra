# DB DR — 같은 Lambda에서 승인

배포 후 us-east-1 → Lambda → **petclinic-dr-failover-start**를 사용한다. 별도 독립 DB 승인 Lambda·CLI·PowerShell 승인 도구는 사용하지 않는다. 아직 apply 전이면 콘솔에 새 코드가 반영된 것이 아니다.

## 시작

```json
{"action":"dr_start","dr_declared":true}
```

응답의 execution_arn을 모든 승인에 그대로 사용한다. DNS 백업·VM·Gateway 승인은 [통합 안내](../azure-preparation/ROUTE53-BACKUP.md)를 따른다. DB Lambda나 기존 독립 DB 상태 머신을 별도 시작하지 않는다.

## DB 계정 접근 차단 확인

Step Functions의 AwsDbBlockResult에서 petclinic_app 로그인 차단·잔여 세션 0·해당 계정 미결 트랜잭션 0을 확인한다.

```json
{
  "action":"AwsDbBlockApproval",
  "execution_arn":"처음 받은 통합 실행 ARN",
  "decision":"ok"
}
```

## AWS·Azure 데이터 비교 확인

AwsAzureDataResult에서 comparison.status·tables·different_tables를 확인한다. 행 수가 같아도 내용이 다르면 불일치다. UNCONFIRMED를 일치나 무손실로 해석하지 않는다.

```json
{
  "action":"AwsAzureDataApproval",
  "execution_arn":"같은 통합 실행 ARN",
  "decision":"ok"
}
```

비교 후 별도 전환 직전 사람 승인은 없다. DB 전환 내부에서 계정 차단 유지·복제 준비 상태를 검사하고, 실패하면 구독 중단 전에 멈춘다.

## DB 전환 완료·앱 기동 승인

AzureAppResult의 app_start·handoff_id와 verification.subscription_stop/after_sequence를 확인한다.

```json
{
  "action":"AzureAppStartApproval",
  "execution_arn":"같은 통합 실행 ARN",
  "decision":"ok"
}
```

각 이벤트에서 inspect는 조회만, no는 해당 승인 Task 실패 종료다. 같은 실행의 현재 단계만 승인할 수 있다. 내부 callback 토큰을 복사하지 않는다. 실패·거부 시 이미 수행된 계정 차단·구독 변경은 자동 복원하지 않는다.

앱 기동 후 같은 실행이 서비스 검증·DNS 승인 단계로 이어진다. [DNS 전환 안내](../traffic-switch/README.md)의 Route53TrafficApproval 이벤트를 사용한다. Done은 외부 DNS·HTTPS 확인까지 완료된 상태다.
