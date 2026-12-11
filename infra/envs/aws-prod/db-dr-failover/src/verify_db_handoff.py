"""기존 start-dr.sh app-start 모드의 읽기 전용 DB 인계 검사."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


def main():
    incident, handoff, host, database = sys.argv[1:]
    if not re.fullmatch(r'[A-Za-z0-9-]{1,40}', incident):
        raise RuntimeError('사고번호 불일치')
    root = Path('/var/lib/petclinic-db-dr')
    if (root / 'active-incident').read_text() != incident:
        raise RuntimeError('현재 DB 전환 사고번호 불일치')
    receipt = json.loads((root / (incident + '-cutover')).read_text())['output']
    if (receipt.get('handoff_id') != handoff or not receipt.get('ready_for_app') or
            not receipt.get('subscription_disabled') or receipt.get('workers') != 0 or
            not receipt.get('sequence_corrected') or time.time() - receipt['observed_at'] > 900):
        raise RuntimeError('DB 전환 완료 증거 불일치·만료')
    if host != 'sample-kc-dev-db-1.postgres.database.azure.com' or database != 'petclinic':
        raise RuntimeError('기존 기동 코드의 DB 대상 불일치')
    env = dict(os.environ, PGHOST=host, PGDATABASE=database, PGPORT='5432',
        PGUSER=os.environ['SPRING_DATASOURCE_USERNAME'], PGPASSWORD=os.environ['SPRING_DATASOURCE_PASSWORD'],
        PGSSLMODE='require', PGCONNECT_TIMEOUT='8',
        PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=15000')
    query = "SELECT json_build_object('disabled',(SELECT NOT subenabled FROM pg_subscription WHERE subname='petclinic_sub'),'workers',(SELECT count(*) FROM pg_stat_subscription WHERE subname='petclinic_sub' AND pid IS NOT NULL));"
    result = subprocess.run(['psql','-X','-w','-qAt','-v','ON_ERROR_STOP=1'],env=env,input=query,
        capture_output=True,text=True,timeout=30)
    if result.returncode or json.loads(result.stdout) != {'disabled': True, 'workers': 0}:
        raise RuntimeError('기동 직전 구독 중단 상태 불일치')


if __name__ == '__main__':
    try:
        main()
    except Exception:
        raise SystemExit('DB 인계 검증 실패. 컨테이너를 기동하지 않습니다')
