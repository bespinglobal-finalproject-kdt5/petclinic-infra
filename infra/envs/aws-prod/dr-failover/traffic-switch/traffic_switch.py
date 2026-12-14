"""앱 기동 이후 읽기 검증·DNS 변경안·승인된 전환·외부 전파 확인. 자동 API 쓰기는 하지 않는다."""
import hashlib
import http.client
import ipaddress
import json
import os
import socket
import ssl
import time
import urllib.request

import boto3
from botocore.config import Config

# [변경]: 이전 orchestration의 검증·DNS 로직을 재사용하되 별도 Lambda 없이 시작 Lambda에 포함한다.
read_route53 = boto3.client('route53', config=Config(connect_timeout=4, read_timeout=8,
    retries={'mode': 'standard', 'total_max_attempts': 2}))
# [변경]: DNS 변경 응답 유실 시 SDK가 같은 변경 배치를 자동으로 재제출하지 않는다.
r53 = boto3.client('route53', config=Config(connect_timeout=4, read_timeout=8,
    retries={'mode': 'standard', 'total_max_attempts': 1}))
DOMAIN = os.environ['DOMAIN'].rstrip('.').lower()
ZONE = os.environ['HOSTED_ZONE_ID']


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'))


def records():
    found = []
    for page in read_route53.get_paginator('list_resource_record_sets').paginate(HostedZoneId=ZONE):
        found.extend(record for record in page['ResourceRecordSets']
                     if record['Name'].rstrip('.').lower() == DOMAIN and record['Type'] in ('A', 'AAAA'))
    return sorted(found, key=lambda record: (record['Type'], record.get('SetIdentifier', '')))


class PinnedHTTPS(http.client.HTTPSConnection):
    # [변경] : curl --resolve와 같이 Azure IP로 연결하되 도메인 SNI·인증서 검증은 유지한다.
    def __init__(self, ip):
        super().__init__(DOMAIN, timeout=20, context=ssl.create_default_context())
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
    from lambda_function import Azure, NETWORK_API, verify_gateway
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
    # [변경]: 비동기 조회의 JSON null은 준비 중으로 처리하고 기존 조회 주소를 유지한다.
    # 실제 Healthy·HTTPS 검증 전에는 DNS 변경안 단계로 진행하지 않는다.
    if health is None:
        return {'ready': False, 'gateway_public_ip': ip,
                'operation_url': headers.get('Location') or headers.get('Azure-AsyncOperation') or operation_url,
                'reason': 'backend_health_pending'}
    if not isinstance(health, dict):
        raise ValueError('Backend health 응답 형식이 올바르지 않습니다')
    if str(health.get('status', '')).lower() in ('failed', 'canceled', 'cancelled'):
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
    if len(healthy) != 1:
        return {'ready': False, 'gateway_public_ip': ip, 'operation_url': None}
    try:
        checks = https_checks(ip)
    except (OSError, ValueError, json.JSONDecodeError):
        return {'ready': False, 'gateway_public_ip': ip, 'operation_url': None,
                'reason': 'https_or_api_not_ready'}
    return {'ready': True, 'gateway_public_ip': ip, 'backend_healthy': True, 'operation_url': None,
            'https': checks, 'api_write_tested': False}



def desired(ip):
    return {'Name': DOMAIN + '.', 'Type': 'A', 'TTL': 60,
            'ResourceRecords': [{'Value': str(ipaddress.IPv4Address(ip))}]}


def plan_dns(data):
    backup = data['backup']
    if backup.get('domain') != DOMAIN or backup.get('zone_id') != ZONE:
        raise ValueError('선언 시 DNS 백업 대상과 다릅니다')
    # [변경]: 현재 DNS 재조회·백업 대조 없이 최초 백업으로 승인 대상 배치를 만든다.
    if data['service'].get('ready') is not True:
        raise ValueError('Gateway·HTTPS·API 검증이 완료되지 않았습니다')
    changes = [{'Action': 'DELETE', 'ResourceRecordSet': record} for record in backup['before']]
    changes.append({'Action': 'CREATE', 'ResourceRecordSet': desired(data['service']['gateway_public_ip'])})
    batch = {'Changes': changes}
    return {'change_batch': batch, 'sha256': hashlib.sha256(canonical(batch).encode()).hexdigest(),
            'azure_ip': data['service']['gateway_public_ip'], 'api_write_tested': False}


def change_dns(data):
    approval = data['dns_approval']
    if (approval.get('approved') is not True or approval.get('stage') != 'dns'
            or approval.get('incident') != data['incident_id']
            or approval.get('plan_sha256') != data['dns']['sha256']):
        raise ValueError('현재 실행의 DNS 변경안 승인이 필요합니다')
    approved_batch = plan_dns(data)
    if approved_batch != data['dns']:
        raise ValueError('승인한 DNS 변경 배치가 달라졌습니다')
    # [변경]: 승인 대기 동안 앱 상태가 바뀌었으면 DNS를 변경하지 않는다. GET 조회만 수행한다.
    https_checks(approved_batch['azure_ip'])
    result = r53.change_resource_record_sets(HostedZoneId=ZONE,
        ChangeBatch={**approved_batch['change_batch'], 'Comment': 'DR ' + data['incident_id']})
    return {'change_id': result['ChangeInfo']['Id'], 'deadline': int(time.time()) + 1800}


def external_check(data):
    if records() != [desired(data['dns']['azure_ip'])]:
        raise ValueError('Route 53 현재 값이 승인한 Azure A 레코드와 다릅니다')
    answers = {}
    for kind in ('A', 'AAAA'):
        url = 'https://cloudflare-dns.com/dns-query?name=' + DOMAIN + '&type=' + kind
        request = urllib.request.Request(url, headers={'Accept': 'application/dns-json'})
        with urllib.request.urlopen(request, timeout=8) as response:
            dns = json.load(response)
        if dns.get('Status') != 0:
            return {'ready': False, 'reason': 'public_dns_not_ready'}
        answers[kind] = sorted(row['data'] for row in dns.get('Answer', [])
                               if row['type'] == (1 if kind == 'A' else 28))
    if answers != {'A': [data['dns']['azure_ip']], 'AAAA': []}:
        return {'ready': False, 'public_dns': answers}
    # [변경]: 실행 환경의 DNS 캐시는 검사하지 않고 공개 DNS 확인 후 승인된 Azure IP로 HTTPS를 검사한다.
    return {'ready': True, 'public_dns': answers,
            'https': https_checks(data['dns']['azure_ip']), 'api_write_tested': False}


def handler(event, context):
    action, data = event['action'], event['data']
    if action == 'traffic_service_check':
        if int(time.time()) > data['health_deadline']:
            raise RuntimeError('Gateway·HTTPS·API 준비 확인 시간 초과. DNS는 변경하지 않았습니다')
        # [변경]: 앞단 문맥과 검사 결과를 함께 반환해 결과 정리 Pass를 없앤다.
        service = gateway_check({'expected_ip': data['expected_ip'],
                                 'operation_url': data.get('service', {}).get('operation_url')})
        return {**data, 'service': service}
    if action == 'traffic_plan_dns':
        return {**data, 'dns': plan_dns(data)}
    if action == 'traffic_change_dns':
        return {**data, 'dns_change': change_dns(data)}
    if action in ('traffic_poll_dns', 'traffic_external_check'):
        if int(time.time()) > data['dns_change']['deadline']:
            raise RuntimeError('DNS 전파 확인 시간 초과. DNS를 자동 원복하지 않습니다')
        if action == 'traffic_poll_dns':
            return {'ready': read_route53.get_change(Id=data['dns_change']['change_id'])['ChangeInfo']['Status'] == 'INSYNC'}
        try:
            return external_check(data)
        except (OSError, json.JSONDecodeError):
            return {'ready': False, 'reason': 'external_lookup_not_ready'}
    raise ValueError('지원하지 않는 트래픽 전환 작업')
