"""로컬에서만 실행: Python·검증된 SDK를 Lambda ZIP으로 패키징한다."""
import argparse
import io
import json
import hashlib
from pathlib import Path
import zipfile


def main():
    root = Path(__file__).resolve().parents[1]
    dist = root / "dist"
    dist.mkdir(exist_ok=True)
    parser = argparse.ArgumentParser()
    parser.add_argument("--sdk-zip", type=Path, default=root.parent / "dr-activation/dist/dr-failover-start.zip")
    args = parser.parse_args()
    if not args.sdk_zip.is_file():
        args.sdk_zip = dist / "db-failover.zip"
    if not args.sdk_zip.is_file():
        parser.error("기존 검증된 DR Lambda ZIP을 --sdk-zip으로 지정하세요")
    sdk_bytes = args.sdk_zip.read_bytes()
    names = ("lambda_function.py", "worker.py", "app_worker.py", "probe.py", "patch_start_dr.py", "verify_db_handoff.py", "approval.py")
    sources = {name: (root / "src" / name).read_bytes() for name in names}

    def write(bundle, name, data):
        # 같은 소스·SDK로 빌드하면 같은 ZIP을 만들어 불필요한 Lambda 변경을 줄인다.
        info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
        bundle.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED)

    with zipfile.ZipFile(dist / "db-failover.zip", "w", zipfile.ZIP_DEFLATED) as bundle:
        for name, content in sources.items():
            write(bundle, name, content)
        # 실행 중인 팀원 Lambda와 같은 boto3/botocore 1.44.22를 포함한다.
        # 런타임 내장 SDK가 새 STS API를 지원한다고 가정하지 않는다.
        with zipfile.ZipFile(io.BytesIO(sdk_bytes)) as sdk:
            for original in sorted(sdk.namelist()):
                name = original.replace("\\", "/")
                if name.endswith("/"):
                    continue
                if name.startswith(("boto3/", "botocore/", "s3transfer/", "jmespath/", "dateutil/", "urllib3/")) or name == "six.py":
                    write(bundle, name, sdk.read(original))
        if "boto3/__init__.py" not in bundle.namelist() or "botocore/__init__.py" not in bundle.namelist():
            raise RuntimeError("기존 ZIP에서 SDK를 찾을 수 없습니다")
    manifest = {"source_sha256": {name: hashlib.sha256(content).hexdigest() for name, content in sources.items()},
                "zip_sha256": hashlib.sha256((dist / "db-failover.zip").read_bytes()).hexdigest()}
    (dist / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("빌드 완료: " + str(dist / "db-failover.zip"))


if __name__ == "__main__":
    main()
