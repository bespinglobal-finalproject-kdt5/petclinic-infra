#!/usr/bin/env python3
"""기존 RDS SG의 EKS/Proxy 허용을 차단하고 업무 DB 세션을 종료·확인한다."""
import ipaddress
from _steps import Blocked, entry, fence_network


def run(cloud, args):
    if not args.writers_stopped:
        raise Blocked('--writers-stopped: 관리/빌드 EC2·배치 등 나머지 업무 쓰기 중단 인계 필요')
    before = cloud.source_action()
    if before['identity']['user'] != 'petclinic':
        raise Blocked('AWS 업무 차단은 관리자 petclinic으로 실행하세요. 앱 계정은 조회 전용 검증에만 사용합니다')
    if before['prepared_transactions']:
        raise Blocked('미해결 prepared transaction 존재')
    for session in before['client_sessions']:
        address = session.get('client_addr')
        if not address or ipaddress.ip_address(address) not in ipaddress.ip_network('10.10.0.0/22'):
            raise Blocked('서비스 VPC 밖의 일반 DB 세션 존재: 소유자가 먼저 처리해야 합니다')
    # 실제 RDS 규칙 백업·EKS/Proxy 허용 제거·기존 업무 연결 종료·재검사.
    return fence_network(cloud, args)

if __name__ == '__main__':
    entry(1, run)
