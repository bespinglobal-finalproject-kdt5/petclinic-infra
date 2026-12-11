"""remote.py의 기존 인증·조회 함수를 재사용하는 단계별 원격 작업."""
import secrets


def source_gate(result):
    # 공유 마스터의 NOLOGIN/일괄 세션 종료로 관리자·복제 접속을 훼손하지 않는다.
    if result['identity']['user'] != 'petclinic':
        raise RuntimeError('최종 중단 확인·대조는 검증한 관리자 petclinic으로 실행하세요')
    if result['client_sessions']:
        raise RuntimeError('AWS 일반 DB 세션이 남아 있습니다. 세션 소유자가 처리한 뒤 확인하세요')
    if result['prepared_transactions']:
        raise RuntimeError('AWS prepared transaction이 남아 있습니다')
    repl = result['replication']
    if len(repl) != 1 or repl[0]['usename'] != 'petclinic_azure' or repl[0]['state'] != 'streaming':
        raise RuntimeError('기존 petclinic_azure 복제 연결이 정상 streaming 상태가 아닙니다')


def terminate_business_connections(env):
    # 실제 EKS/Proxy가 속한 서비스 VPC만 대상. 관리 EC2/복제 세션은 종료하지 않는다.
    # SG로 신규 경로를 막은 뒤 기존 연결도 닫아 SG 연결 추적의 영향을 제거한다.
    if env['PGUSER'] != 'petclinic':
        raise RuntimeError('업무 세션 종료는 검증한 AWS 관리자 petclinic으로만 실행합니다')
    terminated = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM (SELECT pid,"
        "pg_terminate_backend(pid,5000) AS terminated FROM pg_stat_activity "
        "WHERE datname=current_database() AND backend_type='client backend' "
        "AND pid<>pg_backend_pid() AND client_addr <<= inet '10.10.0.0/22') x;", env, write=True)
    if any(not row['terminated'] for row in terminated):
        raise RuntimeError('일부 업무 DB 세션 종료 실패. 네트워크 규칙은 이미 차단 상태입니다')
    for _ in range(5):
        remaining = sql("SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() "
            "AND backend_type='client backend' AND pid<>pg_backend_pid() "
            "AND client_addr <<= inet '10.10.0.0/22';", env)
        if remaining:
            raise RuntimeError('업무 DB 세션 잔존/재연결 발견. SG와 현재 경로 확인 필요')
        time.sleep(2)
    return terminated


def target_gate(result, *, enabled):
    sub = result['subscription']
    if sub['subenabled'] != enabled or set(sub['subpublications']) != {'petclinic_pub'}:
        raise RuntimeError('petclinic_sub의 활성 상태/publication 불일치')
    if {(r['schema'], r['table']) for r in result['relations']} != {('public', t) for t in TABLES}:
        raise RuntimeError('기존 9개 업무 테이블의 구독 범위 불일치')
    if any(r['state'] != 'r' for r in result['relations']):
        raise RuntimeError('구독 테이블 초기 동기화 미완료')
    if (enabled and result['workers'] < 1) or (not enabled and result['workers'] != 0):
        raise RuntimeError('구독 워커 상태 불일치')


def no_azure_was():
    names = command(['docker', 'ps', '--format', '{{.Names}}']).splitlines()
    if {'petclinic-was', 'petclinic-web'}.intersection(names):
        raise RuntimeError('Azure Web/WAS가 실행 중입니다. Azure 담당자가 먼저 중단하세요')


def disable(env):
    before = inspect(env, 'azure')
    target_gate(before, enabled=True)
    if before['tables'] != CONFIG['expected_tables'] or before['errors'] != CONFIG['expected_errors']:
        raise RuntimeError('대조 이후 Azure 데이터/복제 오류 통계가 달라졌습니다')
    running = command(['docker', 'ps', '--format', '{{.Names}}']).splitlines()
    names = [n for n in ('petclinic-web', 'petclinic-was') if n in running]
    if names:
        command(['docker', 'stop', '--time', '30', *names], timeout=90)
    no_azure_was()
    if data_snapshot(env) != CONFIG['expected_tables']:
        raise RuntimeError('Azure WAS 중단 중 데이터 변경 감지. 구독은 아직 활성 상태입니다')
    progress = sql("SELECT to_json(pg_replication_origin_progress('pg_' || "
        "(SELECT oid::text FROM pg_subscription WHERE subname='petclinic_sub'),true)::text);", env)
    # 자동 커밋 후 별도 연결로 확인해야 워커 종료를 관측할 수 있다.
    command(['psql', '-X', '-w', '-q', '-v', 'ON_ERROR_STOP=1'],
            env=dict(env, PGOPTIONS='-c statement_timeout=20000 -c lock_timeout=5000'),
            stdin='ALTER SUBSCRIPTION petclinic_sub DISABLE;')
    for _ in range(30):
        enabled = sql("SELECT to_json(subenabled) FROM pg_subscription WHERE subname='petclinic_sub';", env)
        workers = worker_count(env)
        if not enabled and workers == 0:
            result = inspect(env, 'azure')
            target_gate(result, enabled=False)
            if result['tables'] != CONFIG['expected_tables']:
                raise RuntimeError('DISABLE 중 데이터가 달라졌습니다. 구독은 중단됐으며 상태 조사 필요')
            result['result'] = 'SUBSCRIPTION_DISABLED_WORKERS_ZERO'
            result['origin_flushed_before_disable'] = progress
            return result
        time.sleep(1)
    raise RuntimeError('DISABLE 제출 후 워커 종료 대기 초과. 실제 상태 확인 후 판단하세요')


def crud_sql(test_id):
    # 명시적 음수 ID: 기존 IDENTITY 시퀀스를 검사·호출·변경하지 않는다.
    # INSERT~DELETE를 한 트랜잭션에 넣어 실패 시 테스트 행도 함께 롤백한다.
    return f"""
BEGIN;
DO $dr$
DECLARE affected integer;
BEGIN
 IF EXISTS (SELECT 1 FROM public.owners WHERE id={test_id}) THEN
  RAISE EXCEPTION '테스트 ID 충돌';
 END IF;
 INSERT INTO public.owners(id,first_name,last_name,address,city,telephone)
 VALUES ({test_id},'Dr','Validation','DB DR validation','Seoul','0000000000');
 GET DIAGNOSTICS affected = ROW_COUNT;
 IF affected<>1 OR NOT EXISTS(SELECT 1 FROM public.owners
    WHERE id={test_id} AND city='Seoul') THEN RAISE EXCEPTION 'INSERT/SELECT 검증 실패'; END IF;
 UPDATE public.owners SET city='Busan' WHERE id={test_id};
 GET DIAGNOSTICS affected = ROW_COUNT;
 IF affected<>1 OR NOT EXISTS(SELECT 1 FROM public.owners
    WHERE id={test_id} AND city='Busan') THEN RAISE EXCEPTION 'UPDATE 검증 실패'; END IF;
 DELETE FROM public.owners WHERE id={test_id};
 GET DIAGNOSTICS affected = ROW_COUNT;
 IF affected<>1 OR EXISTS(SELECT 1 FROM public.owners WHERE id={test_id}) THEN
  RAISE EXCEPTION 'DELETE 검증 실패'; END IF;
END $dr$;
COMMIT;
SELECT json_build_object('insert',true,'select',true,'update',true,'delete',true,
 'transaction_committed',true,'test_id',{test_id},'sequence_used',false);
"""


def start_and_write(env):
    import urllib.request
    before = inspect(env, 'azure')
    target_gate(before, enabled=False)
    if before['tables'] != CONFIG['expected_tables']:
        raise RuntimeError('구독 중단 보고서와 현재 Azure 데이터 불일치')
    folder = '/opt/petclinic-dr'
    config = dict(line.split('=', 1) for line in open(folder + '/versions.env')
                  .read().splitlines() if line.strip() and not line.startswith('#'))
    if config.get('PG_HOST') != env['PGHOST'] or config.get('PG_DATABASE') != 'petclinic':
        raise RuntimeError('기존 versions.env의 DB 대상이 검증 대상과 다릅니다')
    options = dict(os.environ, **config, SPRING_DATASOURCE_USERNAME=env['PGUSER'],
                   SPRING_DATASOURCE_PASSWORD=env['PGPASSWORD'], DR_PG_OPTIONS='')
    compose = ['docker', 'compose', '--project-directory', folder, '--env-file',
               folder + '/versions.env', '-f', folder + '/docker-compose.yml']
    command(compose + ['config', '--quiet'], env=options)
    images = command(compose + ['config', '--images'], env=options).splitlines()
    for image in images:
        command(['docker', 'image', 'inspect', image])
    # 기존 failover 모드는 시퀀스를 보정하므로 호출하지 않는다.
    command(compose + ['up', '-d', '--pull', 'never', 'petclinic-was', 'petclinic-web'],
            env=options, timeout=180)
    settings = json.loads(command(['docker', 'inspect', 'petclinic-was']))[0]['Config']['Env']
    actual = dict(s.split('=', 1) for s in settings)
    wanted = 'jdbc:postgresql://' + env['PGHOST'] + ':5432/petclinic?sslmode=require'
    if actual.get('SPRING_DATASOURCE_URL') != wanted or actual.get('SPRING_DATASOURCE_USERNAME') != env['PGUSER']:
        raise RuntimeError('WAS 실제 JDBC 주소/사용자/읽기 전용 해제 상태 불일치')
    for _ in range(45):
        try:
            with urllib.request.urlopen('http://127.0.0.1/readyz', timeout=5) as response:
                if json.load(response).get('status') == 'UP':
                    break
        except Exception:
            pass
        time.sleep(4)
    else:
        raise RuntimeError('WAS readiness 대기 초과. 구독은 중단 상태이며 WAS 로그 확인 필요')
    # 실제 WAS와 같은 Azure 계정으로 SQL CRUD를 수행한다. API 자동 ID 발급 검증은 아니다.
    test_id = -(100000000 + secrets.randbelow(1000000000))
    result = sql(crud_sql(test_id), env, write=True)
    if sql(f'SELECT to_json(EXISTS(SELECT 1 FROM public.owners WHERE id={test_id}));', env):
        raise RuntimeError('테스트 행 삭제 후 재조회 실패')
    after = inspect(env, 'azure')
    target_gate(after, enabled=False)
    if after['tables'] != before['tables']:
        raise RuntimeError('검증 전후 업무 데이터가 달라졌습니다. 다른 쓰기 여부 확인 필요')
    return {'result': 'AZURE_WAS_UP_DB_CRUD_VERIFIED', 'crud': result,
            'subscription': after['subscription'], 'workers': after['workers'],
            'tables': after['tables'], 'sequence': 'NOT_CHECKED_NOT_CHANGED',
            'api_generated_id_tested': False, 'dns_changed': False}


def step_main():
    side = CONFIG['side']
    workloads = None
    if side == 'aws':
        user, password, workloads = source_auth()
        host = 'petclinic-db.ctxvni2x7reb.ap-northeast-2.rds.amazonaws.com'
    else:
        user, password = azure_auth()
        host = 'sample-kc-dev-db-1.postgres.database.azure.com'
    if not user or not password:
        raise RuntimeError('기존 인증정보가 비어 있습니다')
    env = dict(os.environ, PGHOST=host, PGPORT='5432', PGDATABASE='petclinic',
               PGUSER=user, PGPASSWORD=password, PGSSLMODE='require', PGCONNECT_TIMEOUT='10')
    action = CONFIG.get('action', 'inspect')
    if action == 'disable':
        result = disable(env)
    elif action == 'write':
        result = start_and_write(env)
    else:
        terminated = None
        if action == 'terminate-business':
            terminated = terminate_business_connections(env)
        result = inspect(env, side, workloads)
        if side == 'aws':
            result['wal_lsn_observed'] = sql('SELECT to_json(pg_current_wal_lsn()::text);', env)
        if action == 'fence-check':
            source_gate(result)
        if terminated is not None:
            result['terminated_business_sessions'] = terminated
            source_gate(result)
    print(json.dumps(result))


try:
    step_main()
except Exception as error:
    print(json.dumps({'error': str(error) if isinstance(error, RuntimeError)
                     else '원격 단계 실패. 원격 명령 ID와 대상 상태를 확인하세요'}))
    sys.exit(1)
