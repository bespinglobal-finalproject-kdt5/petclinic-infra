"""PDF 런북의 DNS 절차와 기존 앞단·DB 실행을 연결한다."""
import hashlib
import http.client
import ipaddress
import json
import os
import re
import socket
import ssl
import urllib.request
from datetime import datetime, timezone

import boto3
from botocore.config import Config

CFG = Config(connect_timeout=4, read_timeout=12, retries={'mode': 'standard', 'total_max_attempts': 2})
states = boto3.client('stepfunctions', config=CFG)
# [변경] : DNS 변경 응답 유실 시 SDK가 변경을 중복 제출하지 않는다.
r53 = boto3.client('route53', config=Config(connect_timeout=4, read_timeout=12,
    retries={'mode': 'standard', 'total_max_attempts': 1}))
DOMAIN = os.environ['DOMAIN'].rstrip('.').lower()
ZONE = os.environ['ZONE_ID']


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'))


def records():
    found = []
    for page in r53.get_paginator('list_resource_record_sets').paginate(HostedZoneId=ZONE):
        found.extend(r for r in page['ResourceRecordSets'] if r['Name'].lower() == DOMAIN + '.'
                     and r['Type'] in ('A', 'AAAA'))
    return sorted(found, key=lambda r: (r['Type'], r.get('SetIdentifier', '')))


def backup():
    zone = r53.get_hosted_zone(Id=ZONE)['HostedZone']
    if zone['Name'].lower() != DOMAIN + '.' or zone['Config']['PrivateZone']:
        raise ValueError('운영 공개 Hosted Zone 불일치')
    before = records()
    if not any(r['Type'] == 'A' for r in before) or any(r.get('TrafficPolicyInstanceId') for r in before):
        raise ValueError('A 레코드가 없거나 Traffic Flow 관리 대상입니다')
    return {'zone_id': ZONE, 'domain': DOMAIN, 'before': before,
            'observed_at': datetime.now(timezone.utc).isoformat()}


def poll(execution_arn, machine, expected_name):
    expected = machine.replace(':stateMachine:', ':execution:') + ':' + expected_name
    if execution_arn != expected:
        raise ValueError('연결된 하위 실행 ARN 불일치')
    result = states.describe_execution(executionArn=execution_arn)
    if result['status'] == 'RUNNING':
        return {'ready': False, 'execution_arn': execution_arn}
    if result['status'] != 'SUCCEEDED':
        raise RuntimeError('하위 실행 실패. 하위 콘솔에서 원인을 확인하세요: ' + execution_arn)
    return {'ready': True, 'execution_arn': execution_arn, 'output': json.loads(result['output'])}


class PinnedHTTPS(http.client.HTTPSConnection):
    # [변경] : curl --resolve와 같이 Azure IP로 연결하되 도메인 SNI·인증서 검증은 유지한다.
    def __init__(self, ip):
        super().__init__(DOMAIN, timeout=15, context=ssl.create_default_context())
        self.ip = str(ipaddress.IPv4Address(ip))

    def connect(self):
        raw = socket.create_connection((self.ip, 443), timeout=self.timeout)
        self.sock = self._context.wrap_socket(raw, server_hostname=DOMAIN)


def https_checks(ip):
    result = {}
    for path, kind in [('/petclinic/', 'web'), ('/readyz', 'readiness'), ('/petclinic/api/vets', 'api_read')]:
        connection = PinnedHTTPS(ip)
        try:
            connection.request('GET', path, headers={'Host': DOMAIN})
            response = connection.getresponse()
            body = response.read(1048577)
            peer = connection.sock.getpeername()[0] if connection.sock else ip
            if response.status != 200 or len(body) > 1048576:
                raise ValueError('HTTPS 조회 실패: ' + kind)
            if kind == 'readiness' and json.loads(body).get('status') != 'UP':
                raise ValueError('readiness가 UP이 아닙니다')
            if kind == 'api_read':
                rows = json.loads(body)
                if not isinstance(rows, list) or not rows:
                    raise ValueError('vets 조회 결과가 비어 있습니다')
            result[kind] = {'http_status': response.status, 'remote_ip': peer}
        finally:
            connection.close()
    return result


def gateway_check(event):
    # [변경] : 팀원 코드의 Azure 인증·리소스 조회·구성 검증을 복사 수정하지 않고 재사용한다.
    from activation_client import Azure, NETWORK_API, verify_gateway
    azure = Azure()
    gateway = azure.gateway_or_none()
    if not gateway or gateway['properties'].get('provisioningState') != 'Succeeded':
        raise ValueError('Gateway 준비 미완료')
    verify_gateway(azure, gateway)
    ip = azure.public_ip_resource()['properties']['ipAddress']
    if ip != event['expected_ip']:
        raise ValueError('앞단 확인 이후 Azure 공인 IP가 변경됐습니다')
    operation_url = event.get('operation_url')
    health, headers = (azure.call('GET', operation_url) if operation_url else
                       azure.call('POST', f'{azure.gateway}/backendhealth?api-version={NETWORK_API}'))
    if str(health.get('status', '')).lower() in ('failed', 'canceled'):
        raise ValueError('Backend health 비동기 조회 실패')
    if operation_url and str(health.get('status', '')).lower() in ('inprogress', 'running', 'accepted'):
        return {'ready': False, 'gateway_public_ip': ip, 'operation_url': operation_url}
    # Backend health는 비동기 응답일 수 있다. ARM 내부 주소만 허용하는 기존 클라이언트로 조회한다.
    if not health.get('backendAddressPools'):
        url = headers.get('Location') or headers.get('Azure-AsyncOperation')
        if url:
            return {'ready': False, 'gateway_public_ip': ip, 'operation_url': url}
    servers = [server for pool in health.get('backendAddressPools', [])
               for setting in pool.get('backendHttpSettingsCollection', [])
               for server in setting.get('servers', [])]
    healthy = [s for s in servers if s.get('address') == '10.30.0.4' and s.get('health') == 'Healthy']
    if not healthy:
        return {'ready': False, 'gateway_public_ip': ip, 'operation_url': None}
    return {'ready': True, 'gateway_public_ip': ip, 'backend_healthy': True, 'operation_url': None,
            'https': https_checks(ip), 'api_write_tested': False}


def desired(ip):
    return {'Name': DOMAIN + '.', 'Type': 'A', 'TTL': 60,
            'ResourceRecords': [{'Value': str(ipaddress.IPv4Address(ip))}]}


def plan_dns(data):
    if canonical(records()) != canonical(data['backup']['before']):
        raise ValueError('백업 후 운영 DNS가 변경되었습니다')
    changes = [{'Action': 'DELETE', 'ResourceRecordSet': r} for r in data['backup']['before']]
    changes.append({'Action': 'CREATE', 'ResourceRecordSet': desired(data['service']['gateway_public_ip'])})
    batch = {'Changes': changes}
    return {'change_batch': batch, 'sha256': hashlib.sha256(canonical(batch).encode()).hexdigest(),
            'azure_ip': data['service']['gateway_public_ip'], 'api_write_tested': False,
            'operator_write_confirmation_required': True}


def change_dns(data):
    approval = data['dns_approval']
    if (approval.get('approved') is not True or approval.get('stage') != 'dns'
            or approval.get('manual_write_confirmed') is not True
            or approval.get('plan_sha256') != data['dns']['sha256']):
        raise ValueError('DNS·수동 화면 쓰기 확인 승인이 필요합니다')
    current = plan_dns(data)
    if current != data['dns']:
        raise ValueError('승인 대상 DNS 배치가 달라졌습니다')
    # PDF처럼 기존 A·AAAA 전체 DELETE + Azure A CREATE를 한 트랜잭션으로 제출한다.
    return r53.change_resource_record_sets(HostedZoneId=ZONE,
        ChangeBatch={**current['change_batch'], 'Comment': 'DR ' + data['incident_id']})['ChangeInfo']['Id']


def external_check(data):
    if records() != [desired(data['dns']['azure_ip'])]:
        raise ValueError('Route 53 현재 값이 승인한 Azure A 레코드와 다릅니다')
    # [변경] : 공개 리졸버의 A와 AAAA를 검사해 IPv6가 AWS로 남는 경우도 검출한다.
    answers = {}
    for kind in ('A', 'AAAA'):
        url = 'https://cloudflare-dns.com/dns-query?name=' + DOMAIN + '&type=' + kind
        request = urllib.request.Request(url, headers={'Accept': 'application/dns-json'})
        with urllib.request.urlopen(request, timeout=10) as response:
            dns = json.load(response)
        if dns.get('Status') != 0:
            return {'ready': False, 'reason': 'public_dns_not_ready'}
        answers[kind] = sorted(r['data'] for r in dns.get('Answer', []) if r['type'] == (1 if kind == 'A' else 28))
    if answers != {'A': [data['dns']['azure_ip']], 'AAAA': []}:
        return {'ready': False, 'public_dns': answers}
    # 기본 DNS 해석 경로로도 Azure IP가 선택되는지 확인하고 해당 IP에 TLS로 접속한다.
    resolved = sorted({r[4][0] for r in socket.getaddrinfo(DOMAIN, 443, type=socket.SOCK_STREAM)})
    if resolved != [data['dns']['azure_ip']]:
        return {'ready': False, 'public_dns': answers, 'runtime_dns': resolved}
    return {'ready': True, 'public_dns': answers, 'runtime_dns': resolved,
            'https': https_checks(resolved[0]), 'api_write_tested': False}


def handler(event, context):
    action = event['action']
    data = event.get('data', {})
    if action == 'await_dns':
        return {'status': 'waiting_for_dns_approval'}
    if action == 'backup':
        return backup()
    if action == 'poll_front':
        result = poll(data['activation']['ExecutionArn'], os.environ['ACTIVATION_ARN'], data['incident_id'] + '-front')
        if result['ready']:
            output = result['output']
            return {'ready': True, 'db_execution_arn': output['database']['ExecutionArn'],
                    'azure_ip': output['gateway']['response']['gateway_public_ip']}
        return {'ready': False}
    if action == 'poll_db':
        result = poll(data['front']['db_execution_arn'], os.environ['DB_ARN'], data['incident_id'] + '-db')
        if result['ready']:
            remote = result['output']['evidence']['remote']
            if not all(remote.get(k) is True for k in ('was_ready', 'web_ready', 'api_read_tested')):
                raise ValueError('DB·앱 완료 결과 불일치')
        return {'ready': result['ready'], 'execution_arn': data['front']['db_execution_arn']}
    if action == 'plan_dns':
        return plan_dns(data)
    if action == 'change_dns':
        return {'change_id': change_dns(data)}
    if action == 'poll_change':
        return {'ready': r53.get_change(Id=data['change']['change_id'])['ChangeInfo']['Status'] == 'INSYNC'}
    if action == 'external_check':
        return external_check(data)
    raise ValueError('지원하지 않는 action')


def starter(event, context):
    if event.get('dr_declared') is not True:
        raise ValueError('DR 선언·승인을 확인한 뒤 dr_declared: true로 실행하세요')
    arn = os.environ['STATE_MACHINE_ARN']
    active = next(iter(states.get_paginator('list_executions').paginate(
        stateMachineArn=arn, statusFilter='RUNNING').search('executions[]')), None)
    if active:
        raise ValueError('이미 진행 중인 DR 실행이 있습니다: ' + active['executionArn'])
    # [변경] : 콘솔 테스트 요청 ID로 식별자를 만들어 사용자 사고번호 입력을 없앤다.
    incident = 'DR-' + context.aws_request_id.replace('-', '')[:28]
    response = states.start_execution(stateMachineArn=arn, name=incident,
        input=json.dumps({'incident_id': incident}))
    return {'execution_arn': response['executionArn'], 'incident_id': incident}
