"""팀원 ZIP의 원본 파일을 보존하고 통합 진입 파일만 합쳐 새 실행 ZIP을 만든다."""
import hashlib
from io import BytesIO
import json
from pathlib import Path
import zipfile


def main():
    root = Path(__file__).resolve().parents[1]
    original = root / 'dist/dr-failover-start.zip'
    original_bytes = original.read_bytes()
    # [변경]: 폴더는 역할별로 나누고 실행 ZIP에는 모듈을 최상위 이름으로 함께 넣는다.
    source_paths = {'activation_entry.py': root / 'activation_entry.py',
                    'route53_backup.py': root.parent / 'route53-backup/route53_backup.py',
                    'traffic_switch.py': root.parent / 'traffic-switch/traffic_switch.py'}
    sources = {name: path.read_bytes() for name, path in source_paths.items()}
    output = root / 'dist/activation-entry.zip'
    with zipfile.ZipFile(BytesIO(original_bytes)) as team, zipfile.ZipFile(output, 'w') as bundle:
        names = set()
        def write(name, data):
            if name in names or name.startswith('/') or '..' in name.split('/'):
                raise ValueError('중복 또는 허용하지 않는 ZIP 경로')
            names.add(name)
            bundle.writestr(zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0)), data,
                            compress_type=zipfile.ZIP_DEFLATED)
        for old in sorted(team.namelist()):
            name = old.replace('\\', '/')
            if not name.endswith('/'):
                write(name, team.read(old))
        for name, data in sources.items():
            write(name, data)
        if not {'lambda_function.py', 'boto3/__init__.py', 'botocore/__init__.py'}.issubset(names):
            raise ValueError('팀원 코드 또는 SDK가 누락됐습니다')
    assert original.read_bytes() == original_bytes
    manifest = {'source_sha256': {n: hashlib.sha256(v).hexdigest() for n, v in sources.items()},
                'team_zip_sha256': hashlib.sha256(original_bytes).hexdigest(),
                'zip_sha256': hashlib.sha256(output.read_bytes()).hexdigest()}
    (root / 'dist/activation-entry-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('통합 진입 ZIP 빌드 완료. 팀원 원본 ZIP 보존 확인.')


if __name__ == '__main__':
    main()
