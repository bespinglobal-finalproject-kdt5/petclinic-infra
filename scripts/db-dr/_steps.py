"""네 실행 파일의 원격 전달·보고서·순서 검사 공통부. 리소스를 배포하지 않는다."""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import sys
import subprocess

from db_dr import ACCOUNT, Blocked, Cloud, validate, run_json, add_source_arguments

ROOT = Path(__file__).parent
TERRAFORM_DIR = ROOT.parents[1] / 'infra/envs/aws-prod'
STATUSES = {1: 'EKS_PROXY_DB_NETWORK_FENCED',
            2: 'STOPPED_BUSINESS_TABLES_MATCH',
            3: 'SUBSCRIPTION_DISABLED_WORKERS_ZERO',
            4: 'AZURE_WAS_UP_DB_CRUD_VERIFIED'}


class StepCloud(Cloud):
    def __init__(self, args):
        super().__init__(args)
        # 기존 조회 파일의 main은 실행하지 않고 인증·SQL 함수만 원격에 포함한다.
        self.remote = self.remote.split('\nif __name__ == "__main__":', 1)[0]
        self.remote += '\n' + (ROOT / '_step_remote.py').read_text(encoding='utf-8')

    def network_targets(self):
        if not hasattr(self, '_network_targets'):
            # 단계마다 현재 서비스 state를 읽는다. 누락 시 과거 ID로 되돌아가지 않는다.
            result = subprocess.run(
                [self.args.terraform, '-chdir=' + str(self.args.terraform_dir.resolve()),
                 'output', '-json', 'db_dr_network'],
                env=dict(os.environ, AWS_PROFILE=self.args.profile),
                capture_output=True, text=True, timeout=180)
            if result.returncode:
                raise Blocked('Terraform db_dr_network 출력 조회 실패: backend 인증·출력 반영 여부를 확인하세요')
            try:
                targets = json.loads(result.stdout)
                if targets['account_id'] != ACCOUNT or targets['region'] != 'ap-northeast-2':
                    raise Blocked('Terraform 출력의 AWS 계정/리전 불일치')
                groups = [targets[key] for key in (
                    'rds_security_group_id', 'eks_security_group_id', 'proxy_security_group_id')]
                if (any(not isinstance(group, str) or not re.fullmatch(r'sg-(?:[0-9a-f]{8}|[0-9a-f]{17})', group)
                        for group in groups) or len(set(groups)) != 3):
                    raise Blocked('Terraform 출력의 RDS/EKS/Proxy SG ID가 잘못됐습니다')
            except (ValueError, KeyError, TypeError) as error:
                raise Blocked('Terraform db_dr_network 출력 형식/필수 값 오류') from error
            self._network_targets = targets
        return self._network_targets

    def az(self, *parts):
        return run_json([self.args.az, *parts, '--output', 'json'], timeout=420)

    def aws(self, *parts):
        parts = list(parts)
        if '--comment' in parts:
            parts[parts.index('--comment') + 1] = 'PetClinic DB DR ' + getattr(self, 'action', 'inspect')
        return super().aws(*parts)

    def source_action(self, action='inspect'):
        return self.source(action=action)


def timestamp():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def assert_quiet(aws):
    if aws.get('identity', {}).get('user') != 'petclinic':
        raise Blocked('업무 세션 전체 확인에는 검증한 AWS 관리자 petclinic이 필요합니다')
    if aws['client_sessions'] or aws['prepared_transactions']:
        raise Blocked('AWS 잔여 일반 DB 세션 또는 prepared transaction 존재')


def network(cloud):
    targets = cloud.network_targets()
    db_sg = targets['rds_security_group_id']
    blocked_sgs = {targets['eks_security_group_id'], targets['proxy_security_group_id']}
    database = cloud.aws('rds', 'describe-db-instances', '--db-instance-identifier', 'petclinic-db')['DBInstances'][0]
    if {sg['VpcSecurityGroupId'] for sg in database['VpcSecurityGroups']} != {db_sg}:
        raise Blocked('RDS에 연결된 SG가 검증한 구성과 다릅니다')
    rules = cloud.aws('ec2', 'describe-security-group-rules', '--filters', 'Name=group-id,Values=' + db_sg)['SecurityGroupRules']
    inbound = [r for r in rules if not r['IsEgress']]
    blocked = [r for r in inbound if r.get('ReferencedGroupInfo', {}).get('GroupId') in blocked_sgs]
    if any(r.get('IpProtocol') != 'tcp' or r.get('FromPort') != 5432 or r.get('ToPort') != 5432 for r in blocked):
        raise Blocked('EKS/Proxy 허용 포트 범위가 검증한 5432와 다릅니다')
    # 우회 허용 경로가 생기면 임의로 제거하지 않고 중단한다.
    allowed = {'10.20.0.58/32', '10.20.0.18/32', '4.230.9.84/32', '10.30.0.32/27', '10.30.0.4/32'}
    for rule in inbound:
        if rule in blocked:
            continue
        if (rule.get('IpProtocol') != 'tcp' or rule.get('FromPort') != 5432 or rule.get('ToPort') != 5432
                or rule.get('CidrIpv4') not in allowed or rule.get('ReferencedGroupInfo')):
            raise Blocked('검토하지 않은 RDS 인바운드 규칙 발견: 우회 쓰기 경로 검토 필요')
    if not {'10.20.0.18/32', '10.30.0.32/27', '10.30.0.4/32'}.issubset({r.get('CidrIpv4') for r in inbound}):
        raise Blocked('관리 EC2/Azure 복제 서브넷/Azure VM 규칙 확인 불가')
    return {'database_security_group': db_sg, 'writer_security_groups': sorted(blocked_sgs), 'rules': inbound, 'business_rules': blocked}


def assert_network_fenced(cloud):
    state = network(cloud)
    if state['business_rules']:
        raise Blocked('EKS/Proxy DB 신규 진입 규칙이 아직 열려 있습니다')
    return state


def fence_network(cloud, args):
    state = network(cloud)
    expected = {r['ReferencedGroupInfo']['GroupId'] for r in state['business_rules']}
    if expected != set(state['writer_security_groups']):
        raise Blocked('차단 전 EKS/Proxy 두 규칙이 모두 존재해야 합니다. 이전 부분 실행 여부 확인 필요')
    backup = args.folder / '01.network-before.json'
    with backup.open('x', encoding='utf-8') as file:
        json.dump(state, file, ensure_ascii=False, indent=2)
    restore = [{'IpProtocol': 'tcp', 'FromPort': 5432, 'ToPort': 5432,
                'UserIdGroupPairs': [dict(GroupId=r['ReferencedGroupInfo']['GroupId'],
                    **({'Description': r['Description']} if r.get('Description') else {}))
                    for r in state['business_rules']]}]
    with (args.folder / '01.network-restore.json').open('x', encoding='utf-8') as file:
        json.dump(restore, file, ensure_ascii=False, indent=2)
    ids = [r['SecurityGroupRuleId'] for r in state['business_rules']]
    cloud.aws('ec2', 'revoke-security-group-ingress', '--group-id', state['database_security_group'],
              '--security-group-rule-ids', *ids)
    fenced = assert_network_fenced(cloud)
    aws = cloud.source_action('terminate-business')
    assert_quiet(aws)
    return {'aws': aws, 'network': fenced, 'network_backup': str(backup),
            'login_role_changed': False, 'other_writers': 'OPERATIONS_STOP_ATTESTED',
            'scope': 'EKS 직접/Proxy DB 진입 차단 및 서비스 VPC 일반 DB 세션 종료'}


def previous(args, stage):
    path = args.folder / f'{stage:02d}.json'
    record = json.loads(path.read_text(encoding='utf-8'))
    if record.get('incident') != args.incident or record.get('status') != STATUSES[stage]:
        raise Blocked(f'{stage}단계 성공 보고서가 없습니다')
    return record


def compare(cloud):
    assert_network_fenced(cloud)
    first = cloud.source_action('fence-check')
    azure = cloud.target()
    validate(first, azure)
    assert_quiet(first)
    second = cloud.source_action('fence-check')
    validate(second, azure)
    assert_quiet(second)
    if first['tables'] != second['tables']:
        raise Blocked('대조 도중 AWS 업무 데이터 변경 감지')
    return {'aws': second, 'azure': azure,
            'comparison_scope': '기존 9개 업무 테이블의 중단 중 전체 행 해시/건수',
            'final_commit_lsn_proven': False}


def observe(cloud, stage):
    if stage == 1:
        return {'aws': cloud.source_action(), 'network': network(cloud)}
    if stage == 2:
        aws, azure = cloud.source_action(), cloud.target()
        differences = [t for t in aws['tables'] if aws['tables'][t] != azure['tables'][t]]
        return {'aws': aws, 'azure': azure, 'different_tables': differences,
                'tables_match': not differences, 'writes_stopped_verified': False}
    return {'azure': cloud.target()}


def entry(stage, handler):
    parser = argparse.ArgumentParser(description=f'PetClinic DB DR {stage}단계: {STATUSES[stage]}')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', action='store_true', help='기본값: 조회만 실행')
    mode.add_argument('--apply', action='store_true', help='이 단계 실행 및 성공 보고서 발급')
    parser.add_argument('--incident', required=True)
    parser.add_argument('--writers-stopped', action='store_true', help='1단계: 관리·빌드 EC2/배치 등 나머지 쓰기 중단 인계')
    parser.add_argument('--profile', default='my-prod-login')
    parser.add_argument('--aws', default=shutil.which('aws') or 'aws')
    parser.add_argument('--az', default=shutil.which('az') or str(Path.home()/'.local/bin/az'))
    parser.add_argument('--terraform', default=shutil.which('terraform') or 'terraform')
    parser.add_argument('--terraform-dir', type=Path, default=TERRAFORM_DIR,
                        help='공유 서비스 state에 연결된 aws-prod Terraform 루트')
    add_source_arguments(parser)
    parser.add_argument('--reports', type=Path, default=Path.cwd()/'db-dr-reports')
    args = parser.parse_args()
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,80}', args.incident):
        parser.error('사고번호는 영문·숫자·-·_ 1~80자')
    os.umask(0o077)
    args.folder = args.reports / args.incident
    args.folder.mkdir(parents=True, exist_ok=True)
    args.events = []
    report = {'incident': args.incident, 'stage': stage, 'started_at': timestamp(),
              'mode': 'apply' if args.apply else 'check', 'events': args.events,
              'sequence': 'NOT_CHECKED_NOT_CHANGED'}
    path = args.folder / (f'{stage:02d}.json' if args.apply else f'{stage:02d}.check.json')
    if args.apply:
        # 타임아웃/부분 실패 때 같은 변경을 무조건 다시 제출하지 않는다.
        try:
            with (args.folder / f'{stage:02d}.started').open('x', encoding='utf-8') as file:
                json.dump(report, file, ensure_ascii=False)
        except FileExistsError:
            parser.error('이미 시작된 단계입니다. --check로 실제 상태 확인 후 판단하세요')
    code = 0
    try:
        cloud = StepCloud(args)
        cloud.assert_identity()
        report.update(handler(cloud, args) if args.apply else observe(cloud, stage))
        report['status'] = STATUSES[stage] if args.apply else 'OBSERVED_ONLY'
    except Exception as error:
        code = 2
        report['status'] = 'BLOCKED_OR_PARTIAL'
        report['error'] = str(error) if isinstance(error, (Blocked, RuntimeError)) else type(error).__name__
    report['finished_at'] = timestamp()
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    temp.replace(path)
    print(json.dumps({'stage': stage, 'status': report['status'], 'report': str(path),
                      'error': report.get('error'),
                      'different_tables': report.get('different_tables')}, ensure_ascii=False))
    raise SystemExit(code)
