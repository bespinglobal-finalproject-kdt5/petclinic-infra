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
VERIFICATION = {}


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def confirmed_prepare(incident, comparison_confirmed):
    if comparison_confirmed is not True:
        raise RuntimeError("수동 DB 데이터 비교 완료 신호가 필요합니다")
    prepared = json.loads((ROOT / (incident + "-prepare")).read_text())["output"]
    if (prepared.get("status") != "ok" or prepared.get("incident") != incident
            or prepared.get("mode") != "prepare"):
        raise RuntimeError("같은 사고번호의 prepare 완료 기록이 없습니다")
    fence = prepared.get("account_fence", {})
    if fence.get("status") != "ACCOUNT_FENCED" or fence.get("role") != "petclinic_app":
        raise RuntimeError("같은 사고번호의 업무 계정 차단 완료 기록이 없습니다")
    # 데이터 비교는 담당자가 수행한다. 보정 전 스냅샷·승인 만료 시간은 사용하지 않는다.
    return prepared


def secret(name):
    return command(["az", "keyvault", "secret", "show", "--vault-name", "kv-petclinic-dr-01",
                    "--name", name, "--query", "value", "-o", "tsv", "--only-show-errors"]).rstrip("\r\n")


def env_for(host, user, password):
    return dict(os.environ, PGHOST=host, PGDATABASE="petclinic", PGPORT="5432",
                PGUSER=user, PGPASSWORD=password, PGSSLMODE="require", PGCONNECT_TIMEOUT="8")


def source_env():
    # [변경] : 차단 명령은 관리자 연결로만 실행하고 대상 계정은 petclinic_app으로 고정한다.
    if CONFIG.get("source_workload_user", "petclinic_app") != "petclinic_app":
        raise RuntimeError("차단 대상은 petclinic_app만 허용합니다")
    env = env_for(CONFIG["source_db_host"],
                  secret("aws-pg-admin-user"), secret("aws-pg-admin-password"))
    if env["PGUSER"] != "petclinic":
        raise RuntimeError("원본 관리자 불일치")
    return env


def account_state(env):
    return sql("""
SELECT json_build_object(
 'database',current_database(),'admin',current_user,
 'role',(SELECT json_build_object('name',rolname,'oid',oid,'can_login',rolcanlogin,
   'privileged',rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls
     OR pg_has_role(oid,'rds_superuser','MEMBER') OR pg_has_role(oid,'petclinic','MEMBER'))
   FROM pg_roles WHERE rolname='petclinic_app'),
 'sessions',(SELECT count(*) FROM pg_stat_activity
   WHERE usename='petclinic_app' AND backend_type='client backend' AND pid<>pg_backend_pid()),
 'prepared_transactions',(SELECT count(*) FROM pg_prepared_xacts WHERE owner='petclinic_app'));
""", env)


def checked_account(state):
    role = state.get("role")
    if (state.get("database") != "petclinic" or state.get("admin") != "petclinic" or
            not role or role.get("name") != "petclinic_app" or role.get("privileged") is not False):
        raise RuntimeError("AWS 업무 계정 신원·권한 확인 실패")
    return role


# [변경] : prepare에서는 전용 계정을 차단하고, 승인 후 검사에서는 차단 유지 여부만 읽는다.
def fence_account(*, terminate):
    env = source_env()
    state = account_state(env)
    role = checked_account(state)
    # [변경] : 승인 후에는 같은 사고에서 차단한 계정 OID인지도 확인한다.
    path = ROOT / (CONFIG["incident"] + "-aws-account-before.json")
    if path.exists():
        original = json.loads(path.read_text())
        if original.get("oid") != role["oid"] or original.get("name") != "petclinic_app":
            raise RuntimeError("기록된 업무 계정과 현재 계정이 다릅니다")
    elif not terminate:
        raise RuntimeError("같은 사고번호의 업무 계정 차단 기록이 없습니다")
    else:
        # [변경] : 최초 LOGIN 상태를 보존하되 실패·거절 시 자동 LOGIN 복원은 하지 않는다.
        with path.open("x") as file:
            json.dump(role, file)
    if terminate:
        if role["can_login"]:
            # [변경] : NOLOGIN을 먼저 커밋해야 세션 종료 뒤 Proxy가 새 DB 연결을 만들지 못한다.
            if sql("BEGIN; ALTER ROLE petclinic_app NOLOGIN; COMMIT; SELECT to_json(true);",
                   env, write=True) is not True:
                raise RuntimeError("AWS 업무 계정 로그인 차단 미확인")
        for attempt in range(5):
            # [변경] : IP 필터 없이 전용 계정의 모든 일반 세션을 종료해 Proxy 풀도 포함한다.
            terminated = sql("SELECT coalesce(json_agg(pg_terminate_backend(pid,5000)),'[]'::json) "
                "FROM pg_stat_activity WHERE usename='petclinic_app' "
                "AND backend_type='client backend' AND pid<>pg_backend_pid();", env, write=True)
            if any(value is not True for value in terminated):
                raise RuntimeError("AWS 업무 계정 세션 종료 미확인")
            state = account_state(env)
            current = checked_account(state)
            if current["oid"] != role["oid"] or current["can_login"]:
                raise RuntimeError("AWS 업무 계정 차단 상태가 변경됐습니다")
            if state["sessions"] == 0:
                break
            if attempt < 4:
                time.sleep(1)
    current = checked_account(state)
    if (current["can_login"] or state["sessions"] != 0 or
            state["prepared_transactions"] != 0):
        raise RuntimeError("AWS 업무 계정 차단·잔여 세션·미결 트랜잭션 확인 실패")
    return {"status": "ACCOUNT_FENCED", "role": "petclinic_app", "role_oid": current["oid"],
            "login_disabled": True, "sessions": 0, "prepared_transactions": 0,
            "observed_at": int(time.time()), "scope": "PETCLINIC_APP_ONLY",
            "replication_user_preserved": "petclinic_azure", "sg_changed": False}


def transition_checks(env):
    # [변경] : 사람에게 보여 줄 전환 직전 검사는 AWS 업무 세션과 Azure 복제 상태 두 묶음이다.
    aws = fence_account(terminate=False)
    subscription = sql("SELECT row_to_json(x) FROM (SELECT oid,subname,subenabled,subpublications "
        "FROM pg_subscription WHERE subname='petclinic_sub' "
        "AND subdbid=(SELECT oid FROM pg_database WHERE datname=current_database())) x;", env)
    relations = sql("SELECT coalesce(json_agg(x),'[]'::json) FROM ("
        "SELECT n.nspname AS schema,c.relname AS table,r.srsubstate AS state "
        "FROM pg_subscription_rel r JOIN pg_subscription s ON s.oid=r.srsubid "
        "JOIN pg_class c ON c.oid=r.srrelid JOIN pg_namespace n ON n.oid=c.relnamespace "
        "WHERE s.subname='petclinic_sub' AND s.subdbid="
        "(SELECT oid FROM pg_database WHERE datname=current_database()) ORDER BY c.relname) x;", env)
    if not subscription:
        raise RuntimeError("Azure 복제 구독이 없습니다")
    azure = {"subscription": subscription, "relations": relations}
    target_gate(azure, True)
    return {"aws": aws, "azure": azure}


def confirmed_preflight(incident, confirmed, handoff):
    # [변경] : 두 번째 승인 없이 cutover를 직접 호출하거나 다른 조회 결과를 재사용하지 못하게 한다.
    if confirmed is not True:
        raise RuntimeError("전환 직전 상태 승인이 필요합니다")
    record = json.loads((ROOT / (incident + "-preflight")).read_text())["output"]
    if (record.get("status") != "ok" or record.get("incident") != incident or
            record.get("mode") != "preflight" or not handoff or record.get("preflight_id") != handoff):
        raise RuntimeError("같은 사고번호의 전환 직전 상태 기록이 일치하지 않습니다")
    return record


def source_snapshot():
    # [변경] : 계정 차단 완료 후 데이터 비교용 읽기 전용 스냅샷을 조회한다.
    try:
        env = source_env()
        result = inspect(env, "aws")
        return {"status": "OBSERVED", "tables": result["tables"],
                "replication_user_preserved": "petclinic_azure"}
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


def comparison_summary(source, azure):
    # [변경] : 해시는 내부 일치 판정에만 사용하고 콘솔에는 건수·일치 여부·불일치 목록만 표시한다.
    aws_tables = source.get("tables", {})
    azure_tables = azure.get("tables", {})
    tables = []
    for name in probe["TABLES"]:
        aws_row, azure_row = aws_tables.get(name), azure_tables.get(name)
        complete = all(isinstance(row, dict) and isinstance(row.get("count"), int)
                       and isinstance(row.get("sha256"), str) for row in (aws_row, azure_row))
        tables.append({"table": name,
                       "aws_count": aws_row.get("count") if aws_row else None,
                       "azure_count": azure_row.get("count") if azure_row else None,
                       "match": aws_row == azure_row if complete else None})
    status = ("UNCONFIRMED" if any(row["match"] is None for row in tables) else
              "MATCH" if all(row["match"] for row in tables) else "MISMATCH")
    return {"status": status, "tables": tables,
            "different_tables": [row["table"] for row in tables if row["match"] is False]}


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


def data_change_report(before, after):
    # [변경] : 해시 원문·업무 행 없이 단계 전후 건수와 내용 일치 여부만 콘솔에 전달한다.
    rows = []
    for name in probe["TABLES"]:
        left, right = before.get(name), after.get(name)
        rows.append({"table": name,
                     "before_count": left.get("count") if isinstance(left, dict) else None,
                     "after_count": right.get("count") if isinstance(right, dict) else None,
                     "match": left == right if left is not None and right is not None else None})
    return {"data_unchanged": before == after, "tables": rows,
            "different_tables": [row["table"] for row in rows if row["match"] is False]}


def subscription_stop_report(before, after):
    report = data_change_report(before["tables"], after["tables"])
    errors_before, errors_after = before.get("errors") or {}, after.get("errors") or {}
    keys = ("apply_error_count", "sync_error_count")
    valid = all(type(stats.get(key)) is int for stats in (errors_before, errors_after) for key in keys)
    report.update(workers_before=before["workers"], workers_after=after["workers"],
                  subscription_disabled=not after["subscription"]["subenabled"],
                  errors_before={key: errors_before.get(key) for key in keys},
                  errors_after={key: errors_after.get(key) for key in keys},
                  error_delta={key: errors_after[key] - errors_before[key] if valid else None for key in keys},
                  error_stats_unchanged=valid and errors_before == errors_after)
    report["status"] = "PASSED" if (report["data_unchanged"] and report["error_stats_unchanged"]
        and report["subscription_disabled"] and report["workers_after"] == 0) else "FAILED"
    return report


def main():
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    with (ROOT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        incident, mode = CONFIG["incident"], CONFIG["mode"]
        if mode not in ("claim", "fence", "prepare", "preflight", "cutover"):
            raise RuntimeError("DB 작업 모드 불일치")
        # [변경] : 다른 사고가 같은 DB를 조작하지 못하게 한다. 종료 정리 전에는 새 사고를 자동 허용하지 않는다.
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
            # [변경] : 중복 실행 방지 기록만 남기며 네트워크 규칙은 저장하지 않는다.
            output = {"status": "ok", "incident": incident, "mode": mode}
            marker.write_text(json.dumps({"request_hash": digest(CONFIG), "output": output}))
            print(json.dumps(output))
            return
        if not (ROOT / (incident + "-claim")).is_file():
            raise RuntimeError("VM 사고번호 선점 단계 없음")
        if mode in ("preflight", "cutover"):
            confirmed_prepare(incident, CONFIG.get("manual_comparison_confirmed"))
        # [변경]: 통합 cutover는 아래 transition_checks에서 즉시 검사하고, 기존 독립 경로는 preflight 기록도 검증한다.
        if mode == "cutover" and CONFIG.get("automatic_preflight") is not True:
            confirmed_preflight(incident, CONFIG.get("preflight_confirmed"), CONFIG.get("preflight_id"))
        marker.write_text(json.dumps({"request_hash": digest(CONFIG), "status": "STARTED"}))
        command(["az", "login", "--identity", "--output", "none"])
        if mode == "fence":
            # [변경]: 데이터 조회 전에 petclinic_app DB 계정 접근만 차단하고 사람 확인용 결과를 남긴다.
            fence = fence_account(terminate=True)
            output = {"status": "ok", "incident": incident, "mode": mode,
                      "observed_at": int(time.time()), "account_fence": fence}
            marker.write_text(json.dumps({"request_hash": digest(CONFIG), "output": output}, sort_keys=True))
            print(json.dumps(output, separators=(",", ":")))
            return
        env = env_for("sample-kc-dev-db-1.postgres.database.azure.com", secret("pg-admin-user"), secret("pg-admin-password"))
        if not env["PGUSER"] or not env["PGPASSWORD"]:
            raise RuntimeError("Azure DB 인증정보 없음")
        if mode == "preflight":
            # [변경] : 이 단계에서는 데이터 스냅샷·구독 중단·시퀀스 변경·앱 작업을 수행하지 않는다.
            output = {"status": "ok", "incident": incident, "mode": mode,
                      "observed_at": int(time.time()), "preflight": transition_checks(env)}
            output["preflight_id"] = digest(output)
            marker.write_text(json.dumps({"request_hash": digest(CONFIG), "output": output}))
            print(json.dumps(output))
            return
        # [변경]: 비교용 테이블을 읽기 전 먼저 승인된 DB 계정 차단이 유지되는지 확인한다.
        if mode == "prepare" and CONFIG.get("aws_fence_confirmed") is True:
            saved = json.loads((ROOT / (incident + "-fence")).read_text())["output"]
            if (saved.get("status") != "ok" or saved.get("incident") != incident
                    or saved.get("mode") != "fence" or saved.get("account_fence", {}).get("role") != "petclinic_app"):
                raise RuntimeError("같은 사고의 petclinic_app DB 계정 차단 완료 기록이 없습니다")
            fence = fence_account(terminate=False)
        before = inspect(env, "azure")
        target_gate(before, True)
        if mode == "prepare":
            if CONFIG.get("aws_fence_confirmed") is not True:
                # 기존 독립 prepare 실행 경로도 보존한다.
                fence = fence_account(terminate=True)
            source = source_snapshot()
            # [변경] : 원본 쓰기 계정의 신규 연결·기존 세션 차단 후 마지막 복제 반영을 조회한다.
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
            comparison = comparison_summary(source, before)
            result = {"source": source, "azure": before,
                      "comparison": comparison,
                      "tables_match": matches,
                      "zero_loss_proven": False}
        else:
            # [변경] : 승인으로 차단 검사를 우회하지 않는다. 재확인 단계에서는 계정을 다시 변경하지 않는다.
            # [변경] : 사람의 확인 대기 중 상태가 바뀌었으면 쓰기 전환 전에 다시 중단한다.
            fence = transition_checks(env)["aws"]
            source = {"status": "ACCOUNT_FENCED", "workload_user": "petclinic_app"}
            # 수동 비교·보정 후 현재 Azure 스냅샷을 기준으로 이후 자동 변경을 검증한다.
            expected = before
            baseline_observed_at = int(time.time())
            # [변경] : 실패 시에도 마지막 검증 지표를 출력하고 SQL 오류 원문은 노출하지 않는다.
            VERIFICATION.clear()
            VERIFICATION.update(subscription_stop={"status": "PENDING"},
                                after_sequence={"status": "NOT_RUN"},
                                automatic_crud_tested=False, schema_checks_performed=False)
            sql('ALTER SUBSCRIPTION petclinic_sub DISABLE; SELECT to_json(true);', env, write=True)
            for _ in range(45):
                current = inspect(env, "azure")
                if not current["subscription"]["subenabled"] and current["workers"] == 0:
                    break
                time.sleep(1)
            else:
                VERIFICATION["subscription_stop"] = subscription_stop_report(expected, current)
                raise RuntimeError("구독 워커 종료 대기 초과")
            VERIFICATION["subscription_stop"] = subscription_stop_report(expected, current)
            target_gate(current, False)
            if current["tables"] != expected["tables"]:
                raise RuntimeError("구독 중단 도중 데이터 변경. 중단 상태를 유지하고 조사하세요")
            if not VERIFICATION["subscription_stop"]["error_stats_unchanged"]:
                raise RuntimeError("구독 중단 도중 복제 오류 통계 변경. 중단 상태를 유지하고 조사하세요")
            if sql(sequence_sql(), env, write=True) is not True:
                raise RuntimeError("시퀀스 보정 완료 미확인")
            # [변경] : 자동 CRUD 없이 시퀀스 보정 이후 업무 데이터가 보존됐는지만 추가 대조한다.
            after_sequence = data_change_report(expected["tables"], probe["data_snapshot"](env))
            after_sequence["status"] = "PASSED" if after_sequence["data_unchanged"] else "FAILED"
            VERIFICATION["after_sequence"] = after_sequence
            if not after_sequence["data_unchanged"]:
                raise RuntimeError("시퀀스 보정 이후 데이터 변경 감지")
            result = {"subscription_disabled": True, "workers": 0, "sequence_corrected": True,
                      "verification": dict(VERIFICATION), "ready_for_app": True,
                      "manual_comparison_confirmed": True, "source": source,
                      "baseline_observed_at": baseline_observed_at,
                      "was_started": False, "api_write_tested": False, "dns_changed": False}
        output = {"status": "ok", "incident": incident, "mode": mode, "observed_at": int(time.time()),
                  "aws_write_fencing": "ACCOUNT_FENCED", "account_fence": fence, **result}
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
                          "verification": VERIFICATION,
                          "reason": "원격 작업 실패 또는 중복 감지. 자동 복원·재실행 없이 VM·DB 실제 상태를 조사하세요"}))
        raise SystemExit(1)
