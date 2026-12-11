#!/usr/bin/env python3
"""기존 petclinic_sub를 DISABLE하고 해당 워커 종료를 확인한다."""
from _steps import Blocked, compare, entry, previous


def run(cloud, args):
    last = previous(args, 2)
    current = compare(cloud)
    if current['aws']['tables'] != last['aws']['tables']:
        raise Blocked('2단계 성공 이후 AWS 업무 데이터 변경')
    azure = current['azure']
    # 원격 작업은 Web/WAS 중단, DISABLE 자동 커밋, 활성 false/워커 0 확인까지 수행한다.
    return {'azure': cloud.target(action='disable', expected_tables=azure['tables'],
                                  expected_errors=azure['errors'])}

if __name__ == '__main__':
    entry(3, run)
