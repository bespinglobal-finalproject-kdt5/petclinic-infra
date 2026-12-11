"""기존 DB 조회 및 승인된 Azure 구독 중단. 원격 명령의 표준 출력에는 JSON만 쓴다."""
import base64
import hashlib
import json
import os
import subprocess
import sys
import time

TABLES = ("owners", "pets", "roles", "specialties", "types", "users",
          "vet_specialties", "vets", "visits")
CONFIG = globals().get("CONFIG", {})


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


def source_auth():
    # 로컬에서 암호화된 SSH 표준입력으로 받는다. Kubernetes/SSM에는 접속하지 않는다.
    credential = CONFIG.pop('_aws_credential', None)
    if not credential or not credential.get('username') or not credential.get('password'):
        raise RuntimeError('AWS RDS 인증정보가 없습니다. 숨김 입력 또는 기존 Secret을 지정하세요')
    return credential['username'], credential['password'], None


def azure_auth():
    command(["az", "login", "--identity", "--output", "none"])
    subscription = command(["az", "account", "show", "--query", "id", "-o", "tsv"]).strip()
    if subscription != "b560586a-65a7-4ad6-9301-a7ae749b0155":
        raise RuntimeError("Azure VM 관리 ID의 구독 불일치")
    def secret(name):
        return command(["az", "keyvault", "secret", "show", "--vault-name", "kv-petclinic-dr-01",
                        "--name", name, "--query", "value", "-o", "tsv", "--only-show-errors"]).rstrip("\r\n")
    return secret("pg-admin-user"), secret("pg-admin-password")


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


def main():
    side = CONFIG["side"]
    workloads = None
    if side == "aws":
        user, password, workloads = source_auth()
        host = "petclinic-db.ctxvni2x7reb.ap-northeast-2.rds.amazonaws.com"
    else:
        user, password = azure_auth()
        host = "sample-kc-dev-db-1.postgres.database.azure.com"
    if not user or not password:
        raise RuntimeError("기존 자격증명이 비어 있습니다")
    env = dict(os.environ, PGHOST=host, PGPORT="5432", PGDATABASE="petclinic",
               PGUSER=user, PGPASSWORD=password, PGSSLMODE="require", PGCONNECT_TIMEOUT="10")
    result = inspect(env, side, workloads)
    if CONFIG.get("action") == "pause":
        if side != "azure" or not CONFIG.get("operations_attested"):
            raise RuntimeError("승인 없는 구독 중단 요청")
        if result["tables"] != CONFIG["expected_tables"]:
            raise RuntimeError("중단 직전 Azure 데이터가 검증 시점과 다릅니다")
        if result["errors"] != CONFIG["expected_errors"]:
            raise RuntimeError("검증 이후 복제 오류 통계가 변경됐습니다")
        sub = result["subscription"]
        if not sub["subenabled"] or set(sub["subpublications"]) != {"petclinic_pub"}:
            raise RuntimeError("구독 상태/발행 구성이 다릅니다")
        if {(r["schema"],r["table"]) for r in result["relations"]} != {("public",t) for t in TABLES}:
            raise RuntimeError("검토한 기존 9개 업무 테이블과 구독 범위가 다릅니다")
        if any(r["state"] != "r" for r in result["relations"]):
            raise RuntimeError("초기 동기화 미완료")
        running = command(["docker", "ps", "--format", "{{.Names}}"])
        if {"petclinic-web", "petclinic-was"}.intersection(running.splitlines()):
            raise RuntimeError("Azure Web/WAS가 실행 중입니다")
        # 읽기/해시 비교를 최종 commit LSN 증명으로 오인하지 않는다.
        sql("SELECT to_json(pg_replication_origin_progress('pg_' || "
            "(SELECT oid::text FROM pg_subscription WHERE subname='petclinic_sub'),true)::text);", env)
        # ALTER는 자동 커밋, 별도 SQL 세션. 계정/시퀀스/업무 데이터를 변경하지 않는다.
        command(["psql", "-X", "-w", "-q", "-v", "ON_ERROR_STOP=1"],
                env=dict(env, PGOPTIONS="-c statement_timeout=20000 -c lock_timeout=5000"),
                stdin="ALTER SUBSCRIPTION petclinic_sub DISABLE;")
        for _ in range(30):
            enabled = sql("SELECT to_json(subenabled) FROM pg_subscription WHERE subname='petclinic_sub';", env)
            if not enabled and worker_count(env) == 0:
                result["result"] = "REPLICATION_PAUSED_READONLY_ONLY"
                result["write_ready"] = False
                result["dns_switch_allowed"] = False
                print(json.dumps(result))
                return
            time.sleep(1)
        raise RuntimeError("DISABLE 후 워커 종료 미확인. 재실행하지 말고 상태를 확인하세요")
    print(json.dumps(result))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(json.dumps({"error": str(error) if isinstance(error, RuntimeError)
                          else "원격 실행 실패. 비밀값을 포함하지 않는 서비스 로그를 확인하세요"}))
        sys.exit(1)
