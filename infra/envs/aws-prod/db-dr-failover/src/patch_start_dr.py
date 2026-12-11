"""Azure VM에서 사전 설치: 기존 기동 코드를 보존하고 DB 작업 없는 모드만 추가한다."""
from pathlib import Path
import shutil
import subprocess


def patch(source):
    allow = '  pull|check|test|failover|stop) ;;'
    branch = '  failover)\n'
    if '# DB_DR_APP_START_V1' in source:
        return source
    if source.count(allow) != 1 or source.count(branch) != 1:
        raise RuntimeError('기존 start-dr.sh 구조가 변경됐습니다. 자동 패치 중단')
    source = source.replace(allow, '  pull|check|test|failover|stop|app-start) ;;')
    app = '''  app-start)
    # DB_DR_APP_START_V1: DB SQL 변경 없이 기존 Compose·기동 검증 흐름만 재사용한다.
    python3 /opt/petclinic-dr/verify_db_handoff.py "$subscription_name" "${3:?DB 인계 ID 필요}" "$PG_HOST" "$PG_DATABASE"
    unset DR_PG_OPTIONS
    ;;
'''
    return source.replace(branch, app + branch)


def main():
    target = Path('/opt/petclinic-dr/start-dr.sh')
    original = target.read_text()
    updated = patch(original)
    helper = Path(__file__).with_name('verify_db_handoff.py')
    candidate = target.with_name('start-dr.sh.db-dr-candidate')
    candidate.write_text(updated)
    subprocess.run(['bash', '-n', str(candidate)], check=True)
    backup = target.with_name('start-dr.sh.before-db-app-split')
    if updated != original:
        if backup.exists():
            raise RuntimeError('기존 백업이 있습니다. 상태를 조사하세요')
        shutil.copy2(target, backup)
    shutil.copy2(helper, target.with_name('verify_db_handoff.py'))
    candidate.chmod(target.stat().st_mode)
    candidate.replace(target)
    print('app-start 모드 설치 완료. 컨테이너·DB는 실행하지 않았습니다.')


if __name__ == '__main__':
    main()
