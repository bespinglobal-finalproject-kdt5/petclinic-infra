"""컨테이너 담당 실행기: DB 변경 없이 기존 start-dr.sh의 app-start만 호출한다."""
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


def main():
    os.umask(0o077)
    incident, mode = CONFIG['incident'], CONFIG['mode']
    with (ROOT / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if (ROOT / 'active-incident').read_text() != incident:
            raise RuntimeError('DB 담당 사고번호와 다릅니다')
        script = Path('/opt/petclinic-dr/start-dr.sh')
        if mode == 'quiesce':
            # DR 실행이 명시적으로 시작된 뒤, AWS 차단 전 사전 설치만 수행한다.
            # 이 단계는 DB SQL·컨테이너 기동을 하지 않으며 구조가 다르면 중단한다.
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
        elif mode != 'quiesce':
            raise RuntimeError('컨테이너 작업 불일치')
        marker.write_text(json.dumps({'request_hash': request_hash, 'status': 'STARTED'}))
        if mode == 'quiesce':
            names = run(['docker', 'ps', '--format', '{{.Names}}']).splitlines()
            targets = [n for n in ('petclinic-web', 'petclinic-was') if n in names]
            if targets:
                run(['docker', 'stop', '--time', '30', *targets], timeout=90)
            if {'petclinic-web', 'petclinic-was'}.intersection(run(['docker', 'ps', '--format', '{{.Names}}']).splitlines()):
                raise RuntimeError('후보 컨테이너 중단 미확인')
            details = {'containers_stopped': True}
        else:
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
                       'validation': receipt['validation']}
        output = {'status': 'ok', 'incident': incident, 'mode': mode, 'observed_at': int(time.time()), **details}
        marker.write_text(json.dumps({'request_hash': request_hash, 'output': output}))
        print(json.dumps(output))


if __name__ == '__main__':
    try:
        main()
    except Exception:
        print(json.dumps({'status': 'failed', 'reason': '컨테이너 단계 실패. DB를 자동 복원하지 마세요'}))
        raise SystemExit(1)
