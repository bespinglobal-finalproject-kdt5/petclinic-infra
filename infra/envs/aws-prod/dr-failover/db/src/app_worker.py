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
import re
import shlex

ROOT = Path('/var/lib/petclinic-db-dr')


# [변경]: 원본 환경변수·명령 인수는 출력하지 않고 알려진 비밀값과 인증 관련 줄을 마스킹한다.
def safe_text(value, limit=12000):
    if isinstance(value, bytes):
        value = value.decode('utf-8', errors='replace')
    value = str(value or '')
    secrets = [v for k, v in os.environ.items()
               if re.search(r'password|secret|token|credential|api_key', k, re.I) and v]
    try:
        for line in Path('/run/petclinic.env').read_text().splitlines():
            key, separator, raw = line.removeprefix('export ').partition('=')
            if separator and re.search(r'password|secret|token|credential|api_key', key, re.I):
                secrets.extend(shlex.split(raw))
    except (OSError, ValueError):
        # 비밀값을 읽지 못하면 출력 내용을 보수적으로 숨긴다.
        return '[출력 마스킹: 런타임 비밀값을 확인할 수 없음]'
    for secret in sorted(set(secrets), key=len, reverse=True):
        value = value.replace(secret, '[REDACTED]')
    value = '\n'.join('[REDACTED: 인증 관련 출력]' if re.search(
        r'password|secret|token|authorization|credential|jdbc:|https?://[^\s]+[?@]', line, re.I)
        else line for line in value.splitlines())
    return value[-limit:]


class AppCommandError(RuntimeError):
    def __init__(self, operation, kind, returncode, stdout, stderr):
        self.details = {'operation': operation, 'kind': kind, 'exit_code': returncode,
                        'stdout': safe_text(stdout), 'stderr': safe_text(stderr)}
        super().__init__(operation + ': ' + kind)


def run(args, timeout=60, operation='app_command'):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise AppCommandError(operation, 'timeout', None, error.stdout, error.stderr) from None
    if result.returncode:
        raise AppCommandError(operation, 'nonzero_exit', result.returncode,
                              result.stdout, result.stderr)
    return result.stdout


def error_details(error):
    return error.details if isinstance(error, AppCommandError) else {
        'operation': 'app_preparation', 'kind': type(error).__name__,
        'message': safe_text(str(error), 1000)}


def failure_report(error):
    # [변경]: Azure 출력 제한으로 잘려도 조사할 수 있게 VM에는 상세본을, 콘솔에는 작은 요약을 남긴다.
    report = {'status': 'failed', 'incident': CONFIG.get('incident'),
              'mode': CONFIG.get('mode'), 'error': error_details(error)}
    if getattr(error, 'cleanup_error', None):
        report['cleanup_error'] = error_details(error.cleanup_error)
    name = CONFIG.get('incident', '') + '-start_app-error.json'
    if re.fullmatch(r'[A-Za-z0-9-]{1,40}-start_app-error.json', name):
        try:
            path = ROOT / name
            path.write_text(json.dumps(report, ensure_ascii=True))
            path.chmod(0o600)
            report['diagnostic_file'] = str(path)
        except OSError:
            report['diagnostic_save_failed'] = True
    for key in ('error', 'cleanup_error'):
        if key in report:
            report[key] = {k: v[-220:] if isinstance(v, str) else v
                           for k, v in report[key].items()}
    while len(json.dumps(report, ensure_ascii=True).encode()) > 3500:
        for key in ('error', 'cleanup_error'):
            for field in ('stdout', 'stderr', 'message'):
                if isinstance(report.get(key, {}).get(field), str):
                    value = report[key][field]
                    report[key][field] = value[len(value) // 2:]
    return report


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
                run(['python3', str(Path(directory, 'patch_start_dr.py'))], operation='install_app_support')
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
            run(['/opt/petclinic-dr/start-dr.sh', 'app-start', incident, CONFIG['handoff_id']],
                timeout=600, operation='start_dr_app')
        except Exception as original_error:
            # [변경]: 정리 실패가 최초 기동 오류를 덮어쓰지 않도록 별도로 보존한다.
            try:
                run(['docker', 'stop', '--time', '30', 'petclinic-web', 'petclinic-was'],
                    timeout=90, operation='stop_failed_app')
            except Exception as cleanup_error:
                original_error.cleanup_error = cleanup_error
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
    except Exception as error:
        print(json.dumps(failure_report(error), ensure_ascii=True))
        raise SystemExit(1)
