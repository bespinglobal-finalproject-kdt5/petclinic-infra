#!/usr/bin/env python3
"""업무 중단 후 AWS와 Azure의 기존 업무 데이터 적용 상태를 대조한다."""
from _steps import compare, entry, previous


def run(cloud, args):
    previous(args, 1)
    # 네트워크 차단 유지와 잔여 연결을 확인하고 AWS→Azure→AWS 순서로 대조한다.
    return compare(cloud)

if __name__ == '__main__':
    entry(2, run)
