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
    with urllib.request.urlopen(urllib.request.Request(url, data=data), timeout=15) as response:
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
        # [변경] : 원격 출력 마지막 JSON에서 자체 검증 보고서만 가져오고 오류 원문은 버린다.
        try:
            failed = json.loads(view.get("output", "").strip().splitlines()[-1])
            if failed.get("incident") == config["incident"] and failed.get("mode") == config["mode"]:
                log_verification(failed)
        except (ValueError, IndexError, AttributeError):
            pass
        raise RuntimeError("원격 작업 실패. VM 실행 기록을 조사하세요")
    if view.get("executionState") != "Succeeded":
        return None
    output = json.loads(view["output"].strip())
    if output.get("status") != "ok" or output.get("incident") != config["incident"]:
        raise RuntimeError("원격 결과 불일치")
    log_verification(output)
    return output


def handler(event, context):
    incident, mode = event["incident"], event["mode"]
    if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", incident) or mode not in ("prepare", "await_comparison", "preflight", "await_preflight", "await_app_start", "cutover", "start_app"):
        raise ValueError("incident 또는 mode 불일치")
    if mode in ("await_comparison", "await_preflight", "await_app_start"):
        if not event.get("task_token") or not event.get("execution_arn"):
            raise ValueError("같은 실행의 callback 대기 정보가 필요합니다")
        # 토큰은 실행 이력의 TaskScheduled에만 남긴다. 로그·응답·Azure VM에 전달하지 않는다.
        # Lambda를 계속 실행하지 않아도 Step Functions의 callback 태스크가 대기를 유지한다.
        return {"status": {"await_comparison": "waiting_for_manual_comparison", "await_preflight": "waiting_for_preflight_approval", "await_app_start": "waiting_for_app_start_approval"}[mode], "incident": incident,
                "execution_arn": event["execution_arn"]}
    workload_user = event.get("source_workload_user", "petclinic_app")
    if workload_user != "petclinic_app":
        raise ValueError("source_workload_user 불일치")
    request = dict(event)
    if mode == "prepare":
        # [변경] : 사고번호만 선점한다. SG 백업·변경과 앱 사전 중단은 수행하지 않는다.
        if remote_job({"incident": incident, "mode": "claim"}) is None:
            return {"status": "pending", "request": request}
        config = {"incident": incident, "mode": mode,
                  "source_workload_user": workload_user}
    elif mode in ("preflight", "cutover"):
        if request.get("manual_comparison_confirmed") is not True:
            raise ValueError("수동 DB 데이터 비교 완료 신호가 필요합니다")
        # [변경] : 승인 후 원격 worker가 계정 차단을 재확인하고 Azure DB를 전환한다.
        config = {"incident": incident, "mode": mode,
                  "manual_comparison_confirmed": True}
        if mode == "cutover":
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
