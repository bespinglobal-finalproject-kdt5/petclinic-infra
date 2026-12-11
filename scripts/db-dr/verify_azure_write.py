#!/usr/bin/env python3
"""Azure 운영 WAS 기동과 시퀀스를 쓰지 않는 DB CRUD를 검증한다."""
from _steps import assert_network_fenced, assert_quiet, entry, previous


def run(cloud, args):
    paused = previous(args, 3)
    assert_network_fenced(cloud)
    assert_quiet(cloud.source_action())
    # 기존 Compose로 운영 모드 기동 후 명시적 테스트 ID의 DB CRUD를 검증한다.
    return {'azure': cloud.target(action='write', expected_tables=paused['azure']['tables'])}

if __name__ == '__main__':
    entry(4, run)
