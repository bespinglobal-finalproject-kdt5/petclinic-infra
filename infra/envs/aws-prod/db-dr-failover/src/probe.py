"""PostgreSQL 연결·읽기 전용 상태 조회·업무 테이블 해시 공통 함수."""
import hashlib
import json
import os
import subprocess

TABLES = ("owners", "pets", "roles", "specialties", "types", "users",
          "vet_specialties", "vets", "visits")


def command(args, *, env=None, stdin=None, timeout=45):
    result = subprocess.run(args, input=stdin, env=env, capture_output=True,
                            text=True, timeout=timeout)
    if result.returncode:
        # 인증정보나 쿼리 결과가 예외 출력에 섞이지 않게 원문을 내보내지 않는다.
        raise RuntimeError(args[0] + " 실행 실패; 원격 서비스 로그/권한을 별도로 확인하세요")
    return result.stdout


def sql(query, env, *, write=False):
    options = dict(env)
    options["PGOPTIONS"] = ("-c statement_timeout=20000 -c lock_timeout=5000 "
                            "-c default_transaction_read_only=" + ("off" if write else "on"))
    raw = command(["psql", "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1"],
                  env=options, stdin=query)
    return json.loads(raw)






def data_snapshot(env):
    # 동일 READ ONLY 스냅샷에서 기존 9개 테이블만 읽는다. 값은 원격 프로세스 안에서 해시한다.
    parts = []
    for table in TABLES:
        parts.append("SELECT json_build_object('table','" + table + "','rows',"
                     "coalesce(json_agg(to_jsonb(t)), '[]'::json)) FROM public." + table + " t;")
    opts = dict(env, PGOPTIONS="-c statement_timeout=20000 -c default_transaction_read_only=on")
    raw = command(["psql", "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1"], env=opts,
                  stdin="BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;\n" + "\n".join(parts) + "\nCOMMIT;", timeout=90)
    output = {}
    for line in raw.splitlines():
        record = json.loads(line)
        rows = record["rows"]
        encoded = sorted(json.dumps(row, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
                         for row in rows)
        digest = hashlib.sha256(json.dumps(encoded, separators=(",", ":")).encode()).hexdigest()
        output[record["table"]] = {"count": len(rows), "sha256": digest}
    if set(output) != set(TABLES):
        raise RuntimeError("업무 테이블 조회 결과 누락")
    return output


def inspect(env, side, workloads=None):
    identity = sql("SELECT json_build_object('database',current_database(),'user',current_user,"
                   "'version',current_setting('server_version'));", env)
    if identity["database"] != "petclinic":
        raise RuntimeError("대상 DB 불일치")
    result = {"side": side, "identity": identity, "tables": data_snapshot(env)}
    result['connection'] = sql("SELECT json_build_object('source_ip',host(inet_client_addr()),"
        "'server_ip',host(inet_server_addr()),'database',current_database(),'user',current_user);", env)
    if side == 'aws' and result['connection']['source_ip'] != '10.30.0.4':
        raise RuntimeError('AWS RDS 연결 출발지 불일치: ' + str(result['connection']['source_ip']))
    if side == "aws":
        result["workloads"] = workloads
        result['workload_state'] = 'NOT_QUERIED_NO_EKS_ACCESS'
        result["client_sessions"] = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
            "SELECT usename,application_name,host(client_addr) AS client_addr,state FROM pg_stat_activity "
            "WHERE datname=current_database() AND backend_type='client backend' AND pid<>pg_backend_pid()) x;", env)
        result["prepared_transactions"] = sql("SELECT count(*) FROM pg_prepared_xacts WHERE database=current_database();", env)
        result["publications"] = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
            "SELECT pubname,puballtables,pubinsert,pubupdate,pubdelete,pubtruncate FROM pg_publication) x;", env)
        result["publication_tables"] = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
            "SELECT pubname,schemaname,tablename FROM pg_publication_tables WHERE pubname='petclinic_pub') x;", env)
        result["replication"] = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
            "SELECT usename,application_name,state,client_addr::text FROM pg_stat_replication "
            "WHERE application_name='petclinic_sub') x;", env)
    else:
        result["subscription"] = sql("SELECT row_to_json(x) FROM (SELECT oid,subname,subenabled,"
            "subpublications,pg_get_userbyid(subowner) AS owner FROM pg_subscription WHERE subname='petclinic_sub' "
            "AND subdbid=(SELECT oid FROM pg_database WHERE datname=current_database())) x;", env)
        if not result["subscription"]:
            raise RuntimeError("기존 구독 petclinic_sub가 없습니다")
        result["relations"] = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
            "SELECT n.nspname AS schema,c.relname AS table,r.srsubstate AS state FROM pg_subscription_rel r "
            "JOIN pg_subscription s ON s.oid=r.srsubid JOIN pg_class c ON c.oid=r.srrelid "
            "JOIN pg_namespace n ON n.oid=c.relnamespace WHERE s.subname='petclinic_sub') x;", env)
        result["workers"] = worker_count(env)
        result["errors"] = sql("SELECT row_to_json(x) FROM (SELECT apply_error_count,sync_error_count "
                               "FROM pg_stat_subscription_stats WHERE subname='petclinic_sub') x;", env)
        result["origin"] = sql("SELECT row_to_json(x) FROM (SELECT external_id,remote_lsn::text,local_lsn::text "
            "FROM pg_replication_origin_status WHERE external_id='pg_' || "
            "(SELECT oid::text FROM pg_subscription WHERE subname='petclinic_sub')) x;", env)
    return result


def worker_count(env):
    return sql("SELECT count(*) FROM pg_stat_subscription w JOIN pg_subscription s ON s.oid=w.subid "
               "WHERE s.subname='petclinic_sub' AND w.pid IS NOT NULL;", env)
