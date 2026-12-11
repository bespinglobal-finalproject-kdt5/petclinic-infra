"""팀원 ZIP은 수정하지 않고 SDK·Azure 클라이언트를 새 상위 자동화 패키지에 재사용한다."""
import hashlib
import json
from pathlib import Path
import zipfile


def main():
    root = Path(__file__).resolve().parents[1]
    original = root.parent / 'dr-activation/dist/dr-failover-start.zip'
    dist = root / 'dist'
    dist.mkdir(exist_ok=True)
    sources = {p.name: p.read_bytes() for p in sorted((root / 'src').glob('*.py'))}
    with zipfile.ZipFile(original) as team, zipfile.ZipFile(dist / 'orchestration.zip', 'w') as out:
        def write(name, data):
            out.writestr(zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0)), data,
                         compress_type=zipfile.ZIP_DEFLATED)
        for name, data in sources.items():
            write(name, data)
        write('activation_client.py', team.read('lambda_function.py'))
        for name in sorted(team.namelist()):
            if not name.endswith('/') and (name.startswith(('boto3/', 'botocore/', 's3transfer/',
                    'jmespath/', 'dateutil/', 'urllib3/')) or name == 'six.py'):
                write(name, team.read(name))
    manifest = {'sources': {n: hashlib.sha256(b).hexdigest() for n, b in sources.items()},
                'team_zip': hashlib.sha256(original.read_bytes()).hexdigest(),
                'zip': hashlib.sha256((dist / 'orchestration.zip').read_bytes()).hexdigest()}
    (dist / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    main()
