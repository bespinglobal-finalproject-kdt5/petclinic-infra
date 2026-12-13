"""컨테이너 담당 실행기: DB 인계 검증 후 앱을 기동하고 조회 준비 상태를 확인한다."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import base64
import tempfile
import time

ROOT = Path('/var/lib/petclinic-db-dr')


def run(args, timeout=60):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError('기존 컨테이너 작업 실패. 실제 상태를 조사하세요')
    return result.stdout


# [변경] : 앱 기동 승인·DB 인계 증거 검증 후에만 기존 start-dr.sh app-start를 실행한다.
def main():
    os.umask(0o077)
    incident, mode = CONFIG['incident'], CONFIG['mode']
    # [변경] : 명시적인 앱 기동 승인 없이 패치 설치·컨테이너 작업을 시작하지 않는다.
    if mode != 'start_app' or CONFIG.get('app_start_confirmed') is not True:
        raise RuntimeError('Web·WAS 기동 승인이 필요합니다')
    with (ROOT / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if (ROOT / 'active-incident').read_text() != incident:
            raise RuntimeError('DB 담당 사고번호와 다릅니다')
        script = Path('/opt/petclinic-dr/start-dr.sh')
        if mode == 'start_app':
            # [변경] : DB 인계 후 앱 시작 단계에서만 기존 기동 코드의 지원 파일을 설치한다.
            # 기존 prepare 실행 이후 코드가 갱신돼도 최신 인계 검증기를 설치한다.
            # 설치 자체는 DB SQL·컨테이너 기동을 하지 않으며 구조가 다르면 중단한다.
            with tempfile.TemporaryDirectory(prefix='petclinic-app-support-') as directory:
                for name in ('patch_start_dr.py', 'verify_db_handoff.py'):
                    Path(directory, name).write_bytes(base64.b64decode(SUPPORT[name]))
                run(['python3', str(Path(directory, 'patch_start_dr.py'))])
        if ('# DB_DR_APP_START_V1' not in script.read_text() or
                not script.with_name('verify_db_handoff.py').is_file()):
            raise RuntimeError('기존 컨테이너 기동 코드의 app-start 사전 설치가 필요합니다')
        marker = ROOT / (incident + '-' + mode)
        request_hash = hashlib.sha256(json.dumps(CONFIG, sort_keys=True).encode()).hexdigest()
        if marker.exists():
            previous = json.loads(marker.read_text())
            if previous.get('request_hash') != request_hash or 'output' not in previous:
                raise RuntimeError('컨테이너 작업 결과 불명. 자동 재실행 금지')
            print(json.dumps(previous['output']))
            return
        if mode == 'start_app':
            receipt = json.loads((ROOT / (incident + '-cutover')).read_text())['output']
            if not receipt.get('ready_for_app') or receipt.get('handoff_id') != CONFIG.get('handoff_id'):
                raise RuntimeError('DB 인계 증거가 없습니다')
        else:
            raise RuntimeError('컨테이너 작업 불일치')
        marker.write_text(json.dumps({'request_hash': request_hash, 'status': 'STARTED'}))
        # [변경] : 사전 중단 단계는 없애고 승인된 DB 인계 이후 앱 기동만 담당한다.
        try:
            run(['/opt/petclinic-dr/start-dr.sh', 'app-start', incident, CONFIG['handoff_id']], timeout=600)
        except Exception:
            run(['docker', 'stop', '--time', '30', 'petclinic-web', 'petclinic-was'], timeout=90)
            raise
        details = {'was_ready': True, 'web_ready': True, 'api_read_tested': True,
                   'api_write_tested': False, 'dns_changed': False,
                   'db_handoff_id': CONFIG['handoff_id'],
                   'subscription_disabled': receipt['subscription_disabled'],
                   'workers': receipt['workers'], 'sequence_corrected': receipt['sequence_corrected'],
                   'verification': receipt.get('verification', {})}
        output = {'status': 'ok', 'incident': incident, 'mode': mode, 'observed_at': int(time.time()), **details}
        marker.write_text(json.dumps({'request_hash': request_hash, 'output': output}))
        print(json.dumps(output))


if __name__ == '__main__':
    try:
        main()
    except Exception:
        print(json.dumps({'status': 'failed', 'reason': '컨테이너 단계 실패. DB를 자동 복원하지 마세요'}))
        raise SystemExit(1)
