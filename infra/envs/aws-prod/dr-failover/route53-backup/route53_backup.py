"""DNS A·AAAA 백업만 수행하며 DNS 변경·인프라 기동은 하지 않는다."""
from datetime import datetime, timezone
import hashlib
import json
import os
import boto3
from botocore.config import Config

# [변경]: Route 53 백업 구현을 별도 폴더에서 관리하되 기존 Lambda 실행 클라이언트를 재사용한다.
route53 = boto3.client('route53', config=Config(
    connect_timeout=4, read_timeout=10,
    retries={'mode': 'standard', 'total_max_attempts': 2}))


def backup_dns(event, context):
    if not isinstance(event, dict) or event.get('action', 'backup') != 'backup':
        raise ValueError('action은 backup만 허용합니다')
    # [변경] : 선언 전용 Lambda를 추가하지 않고 같은 호출에서 담당자의 선언 확인 후 백업한다.
    if event.get('dr_declared') is not True:
        raise ValueError('DR 선언·승인 후 dr_declared=true로 제출하세요')
    zone_id = os.environ['HOSTED_ZONE_ID']
    domain = os.environ['DOMAIN'].rstrip('.').lower()
    zone = route53.get_hosted_zone(Id=zone_id)['HostedZone']
    # [변경] : 이름이 같은 사설 존이나 잘못 지정한 존의 기록을 백업 성공으로 처리하지 않는다.
    if zone['Name'].rstrip('.').lower() != domain or zone['Config']['PrivateZone']:
        raise ValueError('대상 공개 Hosted Zone이 운영 도메인과 다릅니다')
    before = []
    # [변경] : 모든 페이지를 읽어 weighted/failover A·AAAA 레코드도 원래 속성을 보존한다.
    for page in route53.get_paginator('list_resource_record_sets').paginate(HostedZoneId=zone_id):
        before.extend(record for record in page['ResourceRecordSets']
                      if record['Name'].rstrip('.').lower() == domain
                      and record['Type'] in ('A', 'AAAA'))
    before.sort(key=lambda record: (record['Type'], record.get('SetIdentifier', '')))
    if not any(record['Type'] == 'A' for record in before):
        raise ValueError('운영 A 레코드가 없습니다')
    if any(record.get('TrafficPolicyInstanceId') for record in before):
        raise ValueError('Traffic Flow 관리 레코드는 별도 백업 절차가 필요합니다')
    output = {'dr_declared': True, 'zone_id': zone_id, 'domain': domain, 'before': before,
              'observed_at': datetime.now(timezone.utc).isoformat(),
              'backup_id': context.aws_request_id}
    output['records_sha256'] = hashlib.sha256(json.dumps(
        before, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
    # [변경] : 기존 시작 Lambda의 로그에서 복원용 원본을 찾도록 백업 이벤트를 남긴다.
    # 로그 보존 기간은 Terraform에서 30일이다. 장기 보관이 필요하면 응답 JSON을 별도로 저장한다.
    print(json.dumps({'event': 'route53_records_backup', 'backup': output}, ensure_ascii=False))
    return output
