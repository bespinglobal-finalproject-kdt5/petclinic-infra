#!/usr/bin/env python3
"""로컬 담당자가 실행하는 기존 PetClinic DB DR 진입점. 표준 라이브러리만 사용한다."""
import argparse
import base64
import datetime
import getpass
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

TABLES = {"owners", "pets", "roles", "specialties", "types", "users",
          "vet_specialties", "vets", "visits"}
ACCOUNT = "723926525504"
SUBSCRIPTION = "b560586a-65a7-4ad6-9301-a7ae749b0155"


class Blocked(RuntimeError):
    pass


def run_json(args, *, timeout=180):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise Blocked("CLI 실패: " + args[0] + "; 인증/권한/명령 로그를 확인하세요")
    try:
        return json.loads(result.stdout)
    except ValueError as error:
        raise Blocked("CLI JSON 응답 해석 실패") from error


def validate(aws, azure, *, operations=False):
    if set(aws["tables"]) != TABLES or set(azure["tables"]) != TABLES:
        raise Blocked("기존 업무 테이블 범위 불일치")
    differences = [t for t in sorted(TABLES) if aws["tables"][t] != azure["tables"][t]]
    if differences:
        raise Blocked("업무 데이터 비교 불일치: " + ", ".join(differences))
    sub = azure["subscription"]
    if not sub["subenabled"] or set(sub["subpublications"]) != {"petclinic_pub"}:
        raise Blocked("구독이 활성 상태가 아니거나 publication이 다릅니다")
    relations = azure["relations"]
    if {(r["schema"], r["table"]) for r in relations} != {("public", t) for t in TABLES}:
        raise Blocked("구독의 업무 테이블 범위 불일치")
    if any(r["state"] != "r" for r in relations):
        raise Blocked("초기 동기화 미완료")
    if azure["workers"] < 1 or not azure["origin"] or not azure["errors"]:
        raise Blocked("복제 워커/origin/오류 통계 확인 불가")
    pubs = [p for p in aws["publications"] if p["pubname"] == "petclinic_pub"]
    if len(pubs) != 1 or not all(pubs[0][k] for k in ("pubinsert", "pubupdate", "pubdelete")):
        raise Blocked("업무 INSERT/UPDATE/DELETE 발행 설정 불일치")
    published = {(p["schemaname"], p["tablename"]) for p in aws["publication_tables"]}
    if not {("public", t) for t in TABLES}.issubset(published):
        raise Blocked("AWS publication에 업무 테이블 누락")
    if operations:
        if aws["client_sessions"] or aws["prepared_transactions"]:
            raise Blocked("AWS 잔여 일반 세션 또는 prepared transaction이 있습니다")
        replicas = aws["replication"]
        if len(replicas) != 1 or replicas[0]["usename"] != "petclinic_azure" or replicas[0]["state"] != "streaming":
            raise Blocked("기존 AWS 복제 접속 확인 실패")


class Cloud:
    def __init__(self, args):
        self.args = args
        self.remote = Path(__file__).with_name("remote.py").read_text(encoding="utf-8")

    def aws(self, *parts):
        return run_json([self.args.aws, "--profile", self.args.profile,
                         "--region", "ap-northeast-2", *parts, "--output", "json"])

    def az(self, *parts):
        return run_json([self.args.az, *parts, "--output", "json"])

    def assert_identity(self):
        if self.aws("sts", "get-caller-identity")["Account"] != ACCOUNT:
            raise Blocked("AWS 계정 불일치")
        if self.az("account", "show", "--subscription", SUBSCRIPTION)["id"] != SUBSCRIPTION:
            raise Blocked("Azure 구독 불일치")

    def script(self, config):
        # 설정과 코드를 base64로 전달하여 shell 인수 삽입을 막는다. 비밀값은 전달하지 않는다.
        code = base64.b64encode(self.remote.encode()).decode()
        data = base64.b64encode(json.dumps(config).encode()).decode()
        return ("python3 - <<'PETCLINIC_DB_DR'\nimport base64,json\n"
                "CONFIG=json.loads(base64.b64decode('" + data + "'))\n"
                "exec(compile(base64.b64decode('" + code + "'),'<db-dr-remote>','exec'))\n"
                "PETCLINIC_DB_DR")

    @staticmethod
    def decode(text):
        # Azure stdout/stderr 포장 외의 원격 출력은 JSON 한 줄이다.
        for line in text.splitlines():
            if line.startswith("{"):
                obj = json.loads(line)
                if "error" in obj:
                    raise Blocked(obj["error"])
                return obj
        raise Blocked("원격 JSON 결과가 없습니다. 읽기/쓰기 단계 상태를 확인하세요")

    def source_credentials(self):
        if hasattr(self, '_source_credentials'):
            return self._source_credentials
        secret_id = getattr(self.args, 'aws_db_secret', None)
        if secret_id:
            secret = self.aws('secretsmanager', 'get-secret-value', '--secret-id', secret_id,
                              '--version-stage', 'AWSCURRENT')
            values = json.loads(secret['SecretString'])
            credential = {'username': values['username'], 'password': values['password']}
        else:
            if not sys.stdin.isatty():
                raise Blocked('AWS RDS 비밀번호 숨김 입력에는 터미널이 필요합니다. 기존 Secret은 --aws-db-secret으로 지정하세요')
            credential = {'username': self.args.aws_db_user,
                          'password': getpass.getpass('AWS RDS 관리자 비밀번호 (저장하지 않음): ')}
        if not credential['username'] or not credential['password']:
            raise Blocked('AWS RDS 자격증명이 비어 있습니다')
        self._source_credentials = credential
        return credential

    def source(self, action='inspect'):
        key = Path(self.args.ssh_key).expanduser()
        known_hosts = Path(self.args.ssh_known_hosts).expanduser().resolve()
        if not key.is_file() or not known_hosts.is_file():
            raise Blocked('Azure VM SSH 키와 사전 검증한 known_hosts 파일이 필요합니다')
        host = self.az('vm', 'show', '--subscription', SUBSCRIPTION, '-g', 'FINAL',
                       '-n', 'Pet-DR-vm', '-d', '--query', 'publicIps')
        if not isinstance(host, str) or not re.fullmatch(r'(?:[0-9]{1,3}\.){3}[0-9]{1,3}', host):
            raise Blocked('Azure VM 공인 IPv4 확인 실패')
        # 비밀값은 암호화된 SSH 표준입력으로만 전달한다. 명령행/원격 파일에 저장하지 않는다.
        config = {'side': 'aws', 'action': action, '_aws_credential': self.source_credentials()}
        payload = json.dumps({'config': config, 'code': base64.b64encode(self.remote.encode()).decode()})
        bootstrap = ("sudo -n python3 -c 'import sys,json,base64; p=json.load(sys.stdin); "
                     "CONFIG=p[\"config\"]; exec(compile(base64.b64decode(p[\"code\"]),\"<db-dr-remote>\",\"exec\"))'")
        # Windows 공유 폴더의 0777 키도 원본 권한 변경 없이 임시 0600 사본으로 사용한다.
        with tempfile.TemporaryDirectory(prefix='petclinic-dr-ssh-') as temp:
            private_key = Path(temp) / 'key'
            fd = os.open(private_key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, 'wb') as file:
                file.write(key.read_bytes())
            result = subprocess.run(['ssh', '-T', '-i', str(private_key), '-o', 'IdentitiesOnly=yes',
                '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o',
                'UserKnownHostsFile=' + str(known_hosts), '-o', 'ConnectTimeout=10',
                'azureuser@' + host, bootstrap], input=payload, capture_output=True, text=True, timeout=240)
        self.args.events.append({'transport': 'SSH_AZURE_VM_VPN_RDS', 'action': action, 'vm': 'Pet-DR-vm'})
        if result.returncode:
            if result.stdout.strip().startswith('{'):
                self.decode(result.stdout)
            raise Blocked('Azure VM SSH/원격 SQL 실패. 키·호스트 지문·VPN·DB 인증을 확인하세요')
        return self.decode(result.stdout)

    def target(self, **config):
        result = self.az("vm", "run-command", "invoke", "--subscription", SUBSCRIPTION,
            "-g", "FINAL", "-n", "Pet-DR-vm", "--command-id", "RunShellScript",
            "--scripts", self.script({"side": "azure", "action": "inspect", **config}))
        return self.decode("\n".join(v.get("message", "") for v in result["value"]))


def add_source_arguments(parser):
    parser.add_argument('--ssh-key', type=Path, default=Path.home()/'.ssh/DR-DB-key.pem')
    parser.add_argument('--ssh-known-hosts', type=Path, default=Path.home()/'.ssh/known_hosts')
    parser.add_argument('--aws-db-user', default='petclinic')
    parser.add_argument('--aws-db-secret', help='기존 AWS Secret 이름. 미지정 시 비밀번호 숨김 입력')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("inspect", "compare", "pause"))
    parser.add_argument("--incident", required=True)
    parser.add_argument("--approved-by")
    parser.add_argument("--operations-stopped", action="store_true",
                        help="업무 프로그램/배치/자동재개 중단 인계를 실제 확인한 운영자 선언")
    parser.add_argument("--confirm", choices=("PAUSE-REPLICATION-READONLY",))
    parser.add_argument("--profile", default="my-prod-login")
    parser.add_argument("--aws", default=shutil.which("aws") or "aws")
    parser.add_argument("--az", default=shutil.which("az") or str(Path.home()/".local/bin/az"))
    add_source_arguments(parser)
    parser.add_argument("--reports", type=Path, default=Path.cwd()/"db-dr-reports")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_-]+", args.incident):
        parser.error("사고번호는 영문/숫자/-/_만 허용합니다")
    if args.action == "pause" and not (args.approved_by and args.operations_stopped and args.confirm):
        parser.error("pause에는 --approved-by, --operations-stopped, --confirm이 모두 필요합니다")
    os.umask(0o077)
    args.reports.mkdir(parents=True, exist_ok=True)
    # pause 재시도/부분 실패/중복 실행 방지. 파일이 있으면 운영자가 조사한다.
    lock = args.reports/(args.incident + ".pause-started")
    if args.action == "pause":
        try:
            with lock.open("x", encoding="utf-8") as handle:
                json.dump({"approved_by": args.approved_by, "time": datetime.datetime.now(datetime.timezone.utc).isoformat()}, handle)
        except FileExistsError:
            parser.error("기존 pause 실행 기록이 있습니다. 삭제/재실행하지 말고 원격 상태를 확인하세요")
    args.events = []
    report = {"incident": args.incident, "action": args.action, "events": args.events,
              "sequence": "DEFERRED", "write_ready": False, "dns_switch_allowed": False,
              "source_fence": "OPERATIONS_ATTESTED" if args.operations_stopped else "NOT_CONFIRMED"}
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    status = 0
    try:
        cloud = Cloud(args)
        cloud.assert_identity()
        aws = cloud.source()
        azure = cloud.target()
        report.update(aws=aws, azure=azure)
        if args.action in ("compare", "pause"):
            validate(aws, azure, operations=args.action == "pause")
        if args.action == "pause":
            # 데이터가 양쪽 조회 사이에 바뀌었는지 원본을 다시 확인한다.
            second = cloud.source()
            report["aws_recheck"] = second
            validate(second, azure, operations=True)
            if aws["tables"] != second["tables"]:
                raise Blocked("검사 중 AWS 업무 데이터 변경 감지")
            report["pause_result"] = cloud.target(action="pause", operations_attested=True,
                expected_tables=aws["tables"], expected_errors=azure["errors"])
        report["status"] = "OK" if args.action != "pause" else "REPLICATION_PAUSED_READONLY_ONLY"
    except (Blocked, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        report["status"] = "BLOCKED"
        report["reason"] = str(error)
        status = 2
    finally:
        path = args.reports/(args.incident + "-" + args.action + "-" + stamp + ".json")
        with path.open("x", encoding="utf-8") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2)
        print(json.dumps({"status": report.get("status"), "reason": report.get("reason"),
                          "report": str(path), "write_ready": False,
                          "dns_switch_allowed": False}, ensure_ascii=False))
    return status


if __name__ == "__main__":
    sys.exit(main())
