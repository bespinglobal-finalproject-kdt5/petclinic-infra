"""DB 전용 Lambda. 준비 후 수동 데이터 비교 완료 신호로 자동 전환한다."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import urllib.error
import urllib.parse
import urllib.request

import boto3
from botocore.config import Config

CFG = Config(connect_timeout=4, read_timeout=8,
             retries={"mode": "standard", "total_max_attempts": 2})
sts = boto3.client("sts", region_name="us-east-1", config=CFG)
VM = ("/subscriptions/b560586a-65a7-4ad6-9301-a7ae749b0155/resourceGroups/FINAL"
      "/providers/Microsoft.Compute/virtualMachines/Pet-DR-vm")


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def token():
    assertion = sts.get_web_identity_token(Audience=["api://AzureADTokenExchange"],
        SigningAlgorithm="RS256", DurationSeconds=300, SubjectMode="AWSIdentity")["WebIdentityToken"]
    data = urllib.parse.urlencode({"client_id": os.environ["AZURE_CLIENT_ID"],
        "grant_type": "client_credentials", "scope": "https://management.azure.com/.default",
        "client_assertion_type": "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
        "client_assertion": assertion}).encode()
    url = "https://login.microsoftonline.com/" + os.environ["AZURE_TENANT_ID"] + "/oauth2/v2.0/token"
    # [변경]: Azure 토큰 발급 응답 지연을 허용하도록 요청 대기 시간을 15초에서 35초로 늘린다.
    with urllib.request.urlopen(urllib.request.Request(url, data=data), timeout=35) as response:
        return json.load(response)["access_token"]


def arm(path, method="GET", body=None):
    request = urllib.request.Request("https://management.azure.com" + path,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"}, method=method)
    with urllib.request.urlopen(request, timeout=20) as response:
        raw = response.read()
        return json.loads(raw) if raw else {}


def command_path(incident, mode):
    return VM + "/runCommands/dbdr-" + incident.lower() + "-" + mode


def log_verification(output):
    # [변경] : 검증 지표만 CloudWatch에 구조화 출력한다. 토큰·자격증명·업무 행은 기록하지 않는다.
    if output.get("verification"):
        print(json.dumps({"event": "db_dr_verification", "incident": output.get("incident"),
                          "mode": output.get("mode"), "status": output.get("status"),
                          "handoff_id": output.get("handoff_id", output.get("db_handoff_id")),
                          "verification": output["verification"]}, ensure_ascii=False))


def read_saved_result(config):
    # [변경] : Azure의 마지막 4KB 출력 대신 완료된 VM 기록을 작은 조각으로 읽는다. DB 작업은 실행하지 않는다.
    query = "?api-version=2025-04-01"
    expected = digest(config)

    def part(number):
        path = command_path(config["incident"], config["mode"]) + "-result-" + str(number)
        try:
            remote = arm(path + query + "&$expand=instanceView")
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            # 실제 값은 BASE64로 전달하며 식별자는 handler의 검증을 거친다.
            reader = """import base64,hashlib,json
from pathlib import Path
config=json.loads(base64.b64decode(CONFIG_DATA))
record=json.loads((Path('/var/lib/petclinic-db-dr')/(config['incident']+'-'+config['mode'])).read_text())
assert record.get('request_hash') in (hashlib.sha256(json.dumps(config,sort_keys=True,separators=(',',':')).encode()).hexdigest(),hashlib.sha256(json.dumps(config,sort_keys=True).encode()).hexdigest())
value=record['output']
assert value['incident']==config['incident'] and value['mode']==config['mode'] and value['status']=='ok'
raw=json.dumps(value,sort_keys=True,separators=(',',':'),ensure_ascii=True).encode()
assert 0<len(raw)<=65536
encoded=base64.b64encode(raw).decode()
parts=[encoded[i:i+1800] for i in range(0,len(encoded),1800)]
assert PART_INDEX<len(parts)
print(json.dumps({'part':PART_INDEX,'count':len(parts),'sha256':hashlib.sha256(raw).hexdigest(),'chunk':parts[PART_INDEX]}))
"""
            reader = reader.replace("CONFIG_DATA", repr(base64.b64encode(json.dumps(config).encode()).decode())).replace("PART_INDEX", str(number))
            arm(path + query, "PUT", {"location": "koreacentral", "tags": {"requestHash": expected},
                "properties": {"source": {"script": "python3 - <<'READ_RESULT'\n" + reader + "READ_RESULT"},
                "asyncExecution": True, "timeoutInSeconds": 60, "treatFailureAsDeploymentFailure": True}})
            return None
        if remote.get("tags", {}).get("requestHash") != expected:
            raise ValueError("결과 조회 작업 입력 불일치")
        view = remote.get("properties", {}).get("instanceView", {})
        state = view.get("executionState")
        if state in ("Failed", "Canceled", "TimedOut") or (state == "Succeeded" and view.get("exitCode") != 0):
            raise RuntimeError("저장된 결과 조회 실패. DB 작업은 재실행하지 않습니다")
        if state != "Succeeded":
            return None
        value = json.loads(view.get("output", "").strip())
        if value.get("part") != number or not isinstance(value.get("count"), int) or not 1 <= value["count"] <= 49:
            raise ValueError("결과 조각 번호·크기 불일치")
        return value

    first = part(0)
    if first is None:
        return None
    pieces = [first["chunk"]]
    pending = False
    for number in range(1, first["count"]):
        value = part(number)
        if value is None:
            pending = True
            continue
        if (value["count"], value["sha256"]) != (first["count"], first["sha256"]):
            raise ValueError("서로 다른 결과 조각입니다")
        pieces.append(value["chunk"])
    if pending:
        return None
    raw = base64.b64decode("".join(pieces), validate=True)
    if hashlib.sha256(raw).hexdigest() != first["sha256"]:
        raise ValueError("결과 전송 무결성 검증 실패")
    return json.loads(raw)


# [변경] : Lambda가 SQL을 직접 실행하지 않고 Azure VM 작업을 제출·조회한다. 완료된 작업은 재실행하지 않는다.
def remote_job(config):
    config = {**config, "source_db_host": os.environ["SOURCE_DB_HOST"]}
    path = command_path(config["incident"], config["mode"])
    query = "?api-version=2025-04-01"
    try:
        remote = arm(path + query + "&$expand=instanceView")
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        worker = Path(__file__).with_name("app_worker.py" if config["mode"] == "start_app" else "worker.py").read_bytes()
        probe = Path(__file__).with_name("probe.py").read_bytes()
        support = {name: base64.b64encode(Path(__file__).with_name(name).read_bytes()).decode()
                   for name in ("patch_start_dr.py", "verify_db_handoff.py")}
        script = ("python3 - <<'DB_DR'\nimport base64,json\nSUPPORT=" + repr(support) + "\nPROBE=base64.b64decode('" +
                  base64.b64encode(probe).decode() + "')\nCONFIG=json.loads(base64.b64decode('" +
                  base64.b64encode(json.dumps(config).encode()).decode() + "'))\nexec(compile(base64.b64decode('" +
                  base64.b64encode(worker).decode() + "'),'<db-dr-worker>','exec'))\nDB_DR")
        arm(path + query, "PUT", {"location": "koreacentral", "tags": {"requestHash": digest(config)},
            "properties": {"source": {"script": script}, "asyncExecution": True,
            "timeoutInSeconds": 1200, "treatFailureAsDeploymentFailure": True}})
        return None
    if remote.get("tags", {}).get("requestHash") != digest(config):
        raise ValueError("같은 원격 작업 이름에 다른 입력이 있습니다")
    view = remote.get("properties", {}).get("instanceView", {})
    if (view.get("executionState") in ("Failed", "Canceled", "TimedOut") or
            (view.get("executionState") == "Succeeded" and view.get("exitCode") != 0)):
        # [변경]: VM이 마스킹한 앱 오류 요약을 콘솔·실행 실패 원인에 전달한다. 원격 원문은 출력하지 않는다.
        app_failure = None
        try:
            failed = json.loads(view.get("output", "").strip().splitlines()[-1])
            if failed.get("incident") == config["incident"] and failed.get("mode") == config["mode"]:
                log_verification(failed)
                if (config['mode'] == 'start_app' and failed.get('status') == 'failed'
                        and isinstance(failed.get('error'), dict)):
                    app_failure = {key: failed[key] for key in (
                        'incident', 'mode', 'error', 'cleanup_error', 'diagnostic_file',
                        'diagnostic_save_failed') if key in failed}
        except (ValueError, IndexError, AttributeError):
            pass
        if app_failure is not None:
            detail = json.dumps(app_failure, ensure_ascii=True)
            print(json.dumps({'event': 'db_dr_app_failure', **app_failure}, ensure_ascii=True))
            raise RuntimeError('앱 기동 실패: ' + detail)
        raise RuntimeError("원격 작업 실패. VM 실행 기록을 조사하세요")
    if view.get("executionState") != "Succeeded":
        return None
    try:
        output = json.loads(view.get("output", "").strip())
    except json.JSONDecodeError:
        output = read_saved_result(config)
        if output is None:
            return None
    if (output.get("status") != "ok" or output.get("incident") != config["incident"]
            or output.get("mode") != config["mode"]):
        raise RuntimeError("원격 결과 불일치")
    log_verification(output)
    return output


def handler(event, context):
    incident, mode = event["incident"], event["mode"]
    if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", incident) or mode not in ("fence", "await_fence", "prepare", "await_comparison", "preflight", "await_preflight", "await_app_start", "cutover", "start_app"):
        raise ValueError("incident 또는 mode 불일치")
    if mode in ("await_fence", "await_comparison", "await_preflight", "await_app_start"):
        if not event.get("task_token") or not event.get("execution_arn"):
            raise ValueError("같은 실행의 callback 대기 정보가 필요합니다")
        # 토큰은 실행 이력의 TaskScheduled에만 남긴다. 로그·응답·Azure VM에 전달하지 않는다.
        # Lambda를 계속 실행하지 않아도 Step Functions의 callback 태스크가 대기를 유지한다.
        return {"status": {"await_fence": "waiting_for_db_account_fence_approval", "await_comparison": "waiting_for_manual_comparison", "await_preflight": "waiting_for_preflight_approval", "await_app_start": "waiting_for_app_start_approval"}[mode], "incident": incident,
                "execution_arn": event["execution_arn"]}
    workload_user = event.get("source_workload_user", "petclinic_app")
    if workload_user != "petclinic_app":
        raise ValueError("source_workload_user 불일치")
    request = dict(event)
    if mode in ("fence", "prepare"):
        # [변경] : 사고번호만 선점한다. SG 백업·변경과 앱 사전 중단은 수행하지 않는다.
        if remote_job({"incident": incident, "mode": "claim"}) is None:
            return {"status": "pending", "request": request}
        config = {"incident": incident, "mode": mode,
                  "source_workload_user": workload_user}
        # [변경]: 통합 실행은 DB 계정 차단을 먼저 승인받고 나서 데이터 조회를 시작한다.
        if mode == "prepare" and "aws_fence_confirmed" in request:
            if request["aws_fence_confirmed"] is not True:
                raise ValueError("petclinic_app DB 계정 차단 확인 승인이 필요합니다")
            config["aws_fence_confirmed"] = True
    elif mode in ("preflight", "cutover"):
        if request.get("manual_comparison_confirmed") is not True:
            raise ValueError("수동 DB 데이터 비교 완료 신호가 필요합니다")
        # [변경] : 승인 후 원격 worker가 계정 차단을 재확인하고 Azure DB를 전환한다.
        config = {"incident": incident, "mode": mode,
                  "manual_comparison_confirmed": True}
        if mode == "cutover":
            # [변경]: 통합 경로는 별도 preflight 호출 대신 같은 전환 작업에서 실제 상태를 재검사한다.
            if request.get("automatic_preflight") is True:
                config["automatic_preflight"] = True
            else:
                if request.get("preflight_confirmed") is not True or not request.get("preflight_id"):
                    raise ValueError("전환 직전 상태 승인과 내부 인계 ID가 필요합니다")
                config.update(preflight_confirmed=True, preflight_id=request["preflight_id"])
    else:
        # [변경] : DB 전환 완료만으로 앱을 켜지 않고 별도 기동 승인을 요구한다.
        if request.get("app_start_confirmed") is not True:
            raise ValueError("Web·WAS 기동 승인이 필요합니다")
        config = {"incident": incident, "mode": mode, "handoff_id": request["handoff_id"],
                  "app_start_confirmed": True}
    output = remote_job(config)
    if output is None:
        return {"status": "pending", "request": request}
    evidence = {"observed_at": output["observed_at"], "remote": output}
    return {"status": "done", "request": request, "evidence_sha256": digest(evidence), "evidence": evidence}
