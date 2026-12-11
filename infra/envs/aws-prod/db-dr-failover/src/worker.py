"""Azure VM에서만 실행. 비밀번호·업무 행은 출력하지 않는다."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import time

probe = {"__name__": "db_probe"}
exec(compile(PROBE, "<db-probe>", "exec"), probe)
command, sql = probe["command"], probe["sql"]
inspect = probe["inspect"]
ROOT = Path("/var/lib/petclinic-db-dr")


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def approved_prepare(incident, approval):
    prepared = json.loads((ROOT / (incident + "-prepare")).read_text())["output"]
    evidence = {"observed_at": prepared["observed_at"], "network": prepared["network"], "remote": prepared}
    if not isinstance(approval, dict) or approval.get("evidence_sha256") != digest(evidence):
        raise RuntimeError("④ 검토 증거 해시 불일치")
    if time.time() - prepared["observed_at"] > 900:
        raise RuntimeError("④ 검토 증거 만료")
    if any(not approval.get(k) for k in ("reviewed_by", "loss_assessment", "source_fence_evidence")):
        raise RuntimeError("④ 판단·AWS 재쓰기 차단 근거 누락")
    if approval.get("accept_data_loss_and_split_brain_risk") is not True:
        raise RuntimeError("④ 승인 없음")
    return prepared


def secret(name):
    return command(["az", "keyvault", "secret", "show", "--vault-name", "kv-petclinic-dr-01",
                    "--name", name, "--query", "value", "-o", "tsv", "--only-show-errors"]).rstrip("\r\n")


def env_for(host, user, password):
    return dict(os.environ, PGHOST=host, PGDATABASE="petclinic", PGPORT="5432",
                PGUSER=user, PGPASSWORD=password, PGSSLMODE="require", PGCONNECT_TIMEOUT="8")


def source_session_sql(workload_user):
    if workload_user not in ("petclinic", "petclinic_app"):
        raise ValueError("검토하지 않은 업무 계정입니다")
    # 공유 마스터의 관리 접속·복제 접속은 제외하고 업무 VPC 세션만 종료한다.
    return ("SELECT coalesce(json_agg(pg_terminate_backend(pid,5000)),'[]'::json) "
            "FROM pg_stat_activity WHERE datname=current_database() AND pid<>pg_backend_pid() "
            "AND backend_type='client backend' AND usename='" + workload_user + "' "
            "AND client_addr <<= inet '10.10.0.0/22';")


def source_check():
    # 리전 장애·관리자 Secret 미준비는 성공이 아니라 격리 미확인으로 기록한다.
    try:
        env = env_for(CONFIG["source_db_host"],
                      secret("aws-pg-admin-user"), secret("aws-pg-admin-password"))
        if env["PGUSER"] != "petclinic":
            raise RuntimeError("원본 관리자 불일치")
        workload_user = CONFIG.get("source_workload_user", "petclinic")
        terminated = sql(source_session_sql(workload_user), env, write=True)
        if any(done is not True for done in terminated):
            raise RuntimeError("일부 업무 세션 종료 미확인")
        result = inspect(env, "aws")
        return {"status": "QUIET_AT_OBSERVATION" if not result["client_sessions"] and not result["prepared_transactions"]
                else "UNCONFIRMED", "tables": result["tables"],
                "prepared_transactions": result["prepared_transactions"],
                "client_sessions": len(result["client_sessions"]),
                "workload_user": workload_user, "role_login_changed": False,
                "scope": "WAS_NETWORK_AND_SESSIONS_ONLY", "replication_user_preserved": "petclinic_azure"}
    except Exception:
        return {"status": "UNCONFIRMED", "reason": "원본 SQL·VPN·Key Vault 자격증명 접근 확인 필요"}


def target_gate(value, enabled):
    if value["subscription"]["subenabled"] is not enabled:
        raise RuntimeError("구독 활성 상태 불일치")
    if set(value["subscription"]["subpublications"]) != {"petclinic_pub"}:
        raise RuntimeError("publication 불일치")
    if {(r["schema"], r["table"]) for r in value["relations"]} != {("public", t) for t in probe["TABLES"]}:
        raise RuntimeError("복제 테이블 범위 불일치")
    if any(r["state"] != "r" for r in value["relations"]):
        raise RuntimeError("초기 동기화 미완료")
    if not enabled and value["workers"] != 0:
        raise RuntimeError("복제 워커가 남아 있습니다")


def sequence_sql():
    # 증가형·비순환·컬럼 소유 시퀀스만 지원. 알 수 없는 기본값은 검증 단계에서 거부한다.
    return """
BEGIN;
SELECT pg_advisory_xact_lock(723926525504);
LOCK TABLE public.owners,public.pets,public.roles,public.specialties,public.types,
 public.users,public.vet_specialties,public.vets,public.visits IN ACCESS EXCLUSIVE MODE;
DO $dr$
DECLARE r record; highest bigint; current_value bigint; called boolean; goal bigint;
BEGIN
 FOR r IN
 SELECT s.oid AS seq, n.nspname AS schema_name,t.relname AS table_name,a.attname AS column_name,
        q.seqincrement,q.seqcycle,q.seqmax
 FROM pg_class s JOIN pg_sequence q ON q.seqrelid=s.oid
 JOIN pg_depend d ON d.classid='pg_class'::regclass AND d.objid=s.oid AND d.deptype IN ('a','i')
 JOIN pg_class t ON t.oid=d.refobjid JOIN pg_namespace n ON n.oid=t.relnamespace
 JOIN pg_attribute a ON a.attrelid=t.oid AND a.attnum=d.refobjsubid
 WHERE n.nspname='public' AND t.relname IN
 ('owners','pets','roles','specialties','types','users','vet_specialties','vets','visits')
 LOOP
  IF r.seqincrement<=0 OR r.seqcycle THEN RAISE EXCEPTION '지원하지 않는 시퀀스'; END IF;
  EXECUTE format('SELECT max(%I) FROM %I.%I',r.column_name,r.schema_name,r.table_name) INTO highest;
  EXECUTE format('SELECT last_value,is_called FROM %s',r.seq::regclass) INTO current_value,called;
  IF highest IS NOT NULL THEN
   goal:=greatest(highest,current_value);
   IF goal>r.seqmax-r.seqincrement THEN RAISE EXCEPTION '시퀀스 한계'; END IF;
   PERFORM setval(r.seq::regclass,goal,true);
  END IF;
 END LOOP;
END $dr$;
COMMIT;
SELECT to_json(true);
"""


def validate_schema(env):
    result = sql("SELECT json_build_object('invalid_constraints',(SELECT count(*) FROM pg_constraint c "
        "JOIN pg_class t ON t.oid=c.conrelid JOIN pg_namespace n ON n.oid=t.relnamespace "
        "WHERE n.nspname='public' AND NOT c.convalidated),'prepared',"
        "(SELECT count(*) FROM pg_prepared_xacts WHERE database=current_database()),"
        "'tables',(SELECT count(*) FROM information_schema.tables WHERE table_schema='public' AND "
        "table_name IN ('owners','pets','roles','specialties','types','users','vet_specialties','vets','visits')));", env)
    if result != {"invalid_constraints": 0, "prepared": 0, "tables": 9}:
        raise RuntimeError("스키마·제약조건·미결 트랜잭션 확인 실패")
    # ID 기본값이 소유 시퀀스에 연결돼 있어야 자동 ID 검증 범위에 포함한다.
    ids = sql("SELECT coalesce(json_agg(json_build_object('table',c.table_name,'seq',"
        "pg_get_serial_sequence(format('%I.%I',c.table_schema,c.table_name),c.column_name))), '[]'::json) "
        "FROM information_schema.columns c WHERE c.table_schema='public' AND c.column_name='id' "
        "AND c.table_name IN ('owners','pets','roles','specialties','types','vets','visits');", env)
    if len(ids) != 7 or any(not r["seq"] for r in ids):
        raise RuntimeError("ID 컬럼·소유 시퀀스 범위 불일치")
    for row in ids:
        seq = row["seq"].replace("'", "''")
        if not sql("SELECT to_json(" + " AND ".join("has_sequence_privilege(current_user,'" + seq + "','" + p + "')" for p in ("USAGE", "SELECT", "UPDATE")) + ");", env):
            raise RuntimeError("시퀀스 권한 부족")
    return result


def crud(env):
    # ID를 명시하지 않아 실제 기본 시퀀스를 사용한다. 행은 삭제하고 커밋한다.
    return sql("""BEGIN;
DO $dr$
DECLARE test_id integer; changed integer;
BEGIN
 INSERT INTO public.owners(first_name,last_name,address,city,telephone)
 VALUES('DR','Validation','DR test','Seoul','0000000000') RETURNING id INTO test_id;
 IF NOT EXISTS(SELECT 1 FROM public.owners WHERE id=test_id AND city='Seoul') THEN RAISE EXCEPTION '조회 실패'; END IF;
 UPDATE public.owners SET city='Busan' WHERE id=test_id;
 GET DIAGNOSTICS changed=ROW_COUNT;
 IF changed<>1 OR NOT EXISTS(SELECT 1 FROM public.owners WHERE id=test_id AND city='Busan') THEN RAISE EXCEPTION '수정 실패'; END IF;
 DELETE FROM public.owners WHERE id=test_id;
 GET DIAGNOSTICS changed=ROW_COUNT;
 IF changed<>1 THEN RAISE EXCEPTION '삭제 실패'; END IF;
END $dr$;
COMMIT;
SELECT json_build_object('crud',true,'generated_id',true,'sequence_gap_expected',true);
""", env, write=True)


def main():
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    with (ROOT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        incident, mode = CONFIG["incident"], CONFIG["mode"]
        active = ROOT / "active-incident"
        if active.exists() and active.read_text() != incident:
            raise RuntimeError("다른 사고번호의 전환 기록이 있습니다")
        active.write_text(incident)
        marker = ROOT / (incident + "-" + mode)
        if marker.exists():
            record = json.loads(marker.read_text())
            if record.get("request_hash") != digest(CONFIG) or "output" not in record:
                raise RuntimeError("기존 작업 결과 불명 또는 입력 변경. 재실행 금지")
            print(json.dumps(record["output"], separators=(",", ":")))
            return
        if mode == "claim":
            backup = ROOT / (incident + "-network-before.json")
            with backup.open("x") as file:
                json.dump(CONFIG["backup"], file)
            output = {"status": "ok", "incident": incident, "mode": mode}
            marker.write_text(json.dumps({"request_hash": digest(CONFIG), "output": output}))
            print(json.dumps(output))
            return
        if not (ROOT / (incident + "-claim")).is_file():
            raise RuntimeError("VM 전역 잠금·SG 백업 단계 없음")
        prepared = approved_prepare(incident, CONFIG.get("approval")) if mode == "cutover" else None
        marker.write_text(json.dumps({"request_hash": digest(CONFIG), "status": "STARTED"}))
        command(["az", "login", "--identity", "--output", "none"])
        env = env_for("sample-kc-dev-db-1.postgres.database.azure.com", secret("pg-admin-user"), secret("pg-admin-password"))
        if not env["PGUSER"] or not env["PGPASSWORD"]:
            raise RuntimeError("Azure DB 인증정보 없음")
        names = command(["docker", "ps", "--format", "{{.Names}} "]).splitlines()
        running = [name for name in ("petclinic-was", "petclinic-web") if name in {s.strip() for s in names}]
        if running:
            raise RuntimeError("컨테이너 담당 quiesce 단계가 완료되지 않았습니다")
        before = inspect(env, "azure")
        target_gate(before, True)
        if mode == "prepare":
            source = source_check()
            # 업무 세션 종료 전의 Azure 스냅샷을 최종 증거로 남기지 않는다.
            # 원본을 읽을 수 있으면 마지막 업무 스냅샷 적용을 제한된 시간 동안 기다린다.
            for attempt in range(10):
                before = inspect(env, "azure")
                target_gate(before, True)
                if "tables" not in source or source["tables"] == before["tables"]:
                    break
                if attempt < 9:
                    time.sleep(2)
            before["last_message"] = sql("SELECT row_to_json(x) FROM (SELECT last_msg_send_time,last_msg_receipt_time,"
                "latest_end_lsn::text,latest_end_time FROM pg_stat_subscription WHERE subname='petclinic_sub' AND relid IS NULL) x;", env)
            # 검토 자료는 해시·통계만 포함한다. 원본 접근 실패를 무손실로 해석하지 않는다.
            matches = source.get("tables") == before["tables"] if "tables" in source else None
            source.pop("tables", None)
            result = {"source": source, "azure": before,
                      "tables_match": matches,
                      "zero_loss_proven": False}
        else:
            expected = prepared["azure"]
            if before["tables"] != expected["tables"] or before["errors"] != expected["errors"]:
                raise RuntimeError("④ 승인 후 데이터·복제 오류가 변경됐습니다")
            validate_schema(env)
            sql('ALTER SUBSCRIPTION petclinic_sub DISABLE; SELECT to_json(true);', env, write=True)
            for _ in range(45):
                current = inspect(env, "azure")
                if not current["subscription"]["subenabled"] and current["workers"] == 0:
                    break
                time.sleep(1)
            else:
                raise RuntimeError("구독 워커 종료 대기 초과")
            target_gate(current, False)
            if current["tables"] != expected["tables"]:
                raise RuntimeError("구독 중단 도중 데이터 변경. 중단 상태를 유지하고 조사하세요")
            sql(sequence_sql(), env, write=True)
            schema = validate_schema(env)
            validation = crud(env)
            if probe["data_snapshot"](env) != expected["tables"]:
                raise RuntimeError("CRUD 이후 데이터 변경 감지")
            result = {"subscription_disabled": True, "workers": 0, "sequence_corrected": True,
                      "schema": schema, "validation": validation, "ready_for_app": True,
                      "was_started": False, "api_write_tested": False, "dns_changed": False}
        output = {"status": "ok", "incident": incident, "mode": mode, "observed_at": int(time.time()),
                  "network": CONFIG.get("network", prepared["network"] if prepared else {}), **result}
        if mode == "cutover":
            output["handoff_id"] = digest(output)
        marker.write_text(json.dumps({"request_hash": digest(CONFIG), "output": output}, sort_keys=True))
        print(json.dumps(output, separators=(",", ":")))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # SQL・CLI 예외 원문에는 인증정보·업무 값이 섞일 수 있어 출력하지 않는다.
        print(json.dumps({"status": "failed", "incident": CONFIG["incident"], "mode": CONFIG["mode"],
                          "reason": "원격 작업 실패 또는 중복 감지. 자동 복원·재실행 없이 VM·DB 실제 상태를 조사하세요"}))
        raise SystemExit(1)
