"""Azure DR 앱의 VM 한정 Run Command 권한 설정·확인. DB·VM 실행은 하지 않는다."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

SUBSCRIPTION = 'b560586a-65a7-4ad6-9301-a7ae749b0155'
TENANT = 'df9bad6f-9a31-4eec-b9fa-f6955eae81bd'
CLIENT_ID = 'b7db2924-c7f2-46a2-a1b1-5d4d05148fc6'
PRINCIPAL = '6c354567-9490-405a-8178-1dd772c6de19'
GROUP = '/subscriptions/' + SUBSCRIPTION + '/resourceGroups/FINAL'
VM = GROUP + '/providers/Microsoft.Compute/virtualMachines/Pet-DR-vm'
ROLE = 'PetClinic-DR-VM-RunCommand'
ACTIONS = {
    'Microsoft.Compute/virtualMachines/read',
    'Microsoft.Compute/virtualMachines/runCommands/read',
    'Microsoft.Compute/virtualMachines/runCommands/write',
}


def run(az, *args):
    result = subprocess.run([az, *args, '--only-show-errors', '-o', 'json'],
                            capture_output=True, text=True, timeout=90)
    if result.returncode:
        raise RuntimeError('Azure CLI 실패: ' + result.stderr.strip())
    return json.loads(result.stdout) if result.stdout.strip() else None


def assert_role(role):
    permissions = role['permissions']
    if (not (role.get('isCustom') or role.get('roleType') == 'CustomRole') or len(permissions) != 1 or
            set(permissions[0].get('actions', [])) != ACTIONS or
            permissions[0].get('notActions') or permissions[0].get('dataActions') or
            permissions[0].get('notDataActions') or
            {s.lower() for s in role['assignableScopes']} != {GROUP.lower()}):
        raise RuntimeError('동일 이름의 기존 역할 구성이 다릅니다. 임의 변경하지 않습니다.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--configure', action='store_true', help='권한을 실제 생성·할당한다. 생략 시 조회만 한다.')
    parser.add_argument('--az', default=shutil.which('az') or str(Path.home()/'.local/bin/az'))
    args = parser.parse_args()
    account = run(args.az, 'account', 'show', '--subscription', SUBSCRIPTION)
    if account['id'] != SUBSCRIPTION or account['tenantId'] != TENANT:
        raise RuntimeError('Azure 계정·테넌트 불일치')
    sp = run(args.az, 'ad', 'sp', 'show', '--id', CLIENT_ID)
    if sp['id'] != PRINCIPAL or sp['appId'] != CLIENT_ID or not sp.get('accountEnabled'):
        raise RuntimeError('검토한 DR 앱 principal과 다릅니다')
    roles = run(args.az, 'role', 'definition', 'list', '--name', ROLE, '--subscription', SUBSCRIPTION)
    if len(roles) > 1:
        raise RuntimeError('역할 이름이 중복됩니다')
    if not roles:
        if not args.configure:
            print(json.dumps({'status': 'MISSING_ROLE', 'principal': PRINCIPAL, 'scope': VM}))
            return
        definition = {'Name': ROLE, 'IsCustom': True,
            'Description': 'PetClinic DR VM의 managed Run Command 조회·실행. 전원·삭제·네트워크 변경 불허.',
            'Actions': sorted(ACTIONS), 'NotActions': [], 'DataActions': [], 'NotDataActions': [],
            'AssignableScopes': [GROUP]}
        with tempfile.TemporaryDirectory(prefix='petclinic-runcommand-role-') as folder:
            path = Path(folder)/'role.json'
            path.write_text(json.dumps(definition), encoding='utf-8')
            created = run(args.az, 'role', 'definition', 'create', '--role-definition', str(path), '--subscription', SUBSCRIPTION)
        roles = [created]
    role = roles[0]
    assert_role(role)
    role_id = role['id']
    assignments = run(args.az, 'role', 'assignment', 'list', '--assignee-object-id', PRINCIPAL,
                      '--scope', VM, '--include-inherited', '--subscription', SUBSCRIPTION)
    matching = [a for a in assignments if a['roleDefinitionId'].lower() == role_id.lower() and a['scope'].lower() == VM.lower()]
    if not matching and args.configure:
        run(args.az, 'role', 'assignment', 'create', '--assignee-object-id', PRINCIPAL,
            '--assignee-principal-type', 'ServicePrincipal', '--role', role_id, '--scope', VM,
            '--subscription', SUBSCRIPTION)
        assignments = run(args.az, 'role', 'assignment', 'list', '--assignee-object-id', PRINCIPAL,
                          '--scope', VM, '--include-inherited', '--subscription', SUBSCRIPTION)
        matching = [a for a in assignments if a['roleDefinitionId'].lower() == role_id.lower() and a['scope'].lower() == VM.lower()]
    if args.configure and not matching:
        raise RuntimeError('할당 제출 후 재조회 미확인. 전파·실제 할당 상태를 조사하세요.')
    print(json.dumps({'status': 'ASSIGNED' if matching else 'MISSING_ASSIGNMENT',
        'principal': PRINCIPAL, 'scope': VM, 'role': ROLE, 'actions': sorted(ACTIONS),
        'power_control_granted': False, 'db_or_containers_executed': False}, ensure_ascii=False))


if __name__ == '__main__':
    main()
