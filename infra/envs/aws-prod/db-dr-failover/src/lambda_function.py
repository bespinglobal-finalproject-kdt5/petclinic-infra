"""DB 전용 Lambda. 사전 준비와 승인 후 전환은 서로 다른 실행이다."""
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
from botocore.exceptions import ClientError
from botocore.exceptions import EndpointConnectionError, ReadTimeoutError, ConnectTimeoutError

CFG = Config(connect_timeout=4, read_timeout=8,
             retries={"mode": "standard", "total_max_attempts": 2})
sts = boto3.client("sts", region_name="us-east-1", config=CFG)
ec2 = boto3.client("ec2", region_name="ap-northeast-2", config=CFG)
VM = ("/subscriptions/b560586a-65a7-4ad6-9301-a7ae749b0155/resourceGroups/FINAL"
      "/providers/Microsoft.Compute/virtualMachines/Pet-DR-vm")
SG = os.environ["RDS_SECURITY_GROUP_ID"]
WRITERS = set(json.loads(os.environ["WRITER_SECURITY_GROUP_IDS"]))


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


def network_snapshot():
    try:
        return {"rules": ec2.describe_security_group_rules(Filters=[{"Name": "group-id", "Values": [SG]}])["SecurityGroupRules"]}
    except (ClientError, EndpointConnectionError, ReadTimeoutError, ConnectTimeoutError):
        return {"rules": [], "status": "UNCONFIRMED"}


def fence(backup):
    # 변경 전 원본은 claim 단계에서 Azure VM 디스크에 저장한 상태여야 한다.
    try:
        selected = [r for r in backup["rules"] if not r["IsEgress"] and
                    r.get("ReferencedGroupInfo", {}).get("GroupId") in WRITERS and
                    r["IpProtocol"] == "tcp" and r.get("FromPort") == 5432 and r.get("ToPort") == 5432]
        if backup.get("status") == "UNCONFIRMED":
            return {"status": "UNCONFIRMED"}
        for rule in selected:
            try:
                ec2.revoke_security_group_ingress(GroupId=SG, SecurityGroupRuleIds=[rule["SecurityGroupRuleId"]])
            except ClientError as error:
                if error.response["Error"]["Code"] != "InvalidSecurityGroupRuleId.NotFound":
                    raise
        remaining = ec2.describe_security_group_rules(Filters=[{"Name": "group-id", "Values": [SG]}])["SecurityGroupRules"]
        if any(r["SecurityGroupRuleId"] in {s["SecurityGroupRuleId"] for s in selected} for r in remaining):
            raise RuntimeError("SG 차단 재조회 실패")
        return {"status": "EKS_PROXY_RULES_REMOVED", "removed": len(selected), "other_writers_fenced": False}
    except (ClientError, EndpointConnectionError, ReadTimeoutError, ConnectTimeoutError):
        return {"status": "UNCONFIRMED"}


def command_path(incident, mode):
    return VM + "/runCommands/dbdr-" + incident.lower() + "-" + mode


def remote_job(config):
    config = {**config, "source_db_host": os.environ["SOURCE_DB_HOST"]}
    path = command_path(config["incident"], config["mode"])
    query = "?api-version=2025-04-01"
    try:
        remote = arm(path + query + "&$expand=instanceView")
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        worker = Path(__file__).with_name("app_worker.py" if config["mode"] in ("quiesce", "start_app") else "worker.py").read_bytes()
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
    if view.get("executionState") in ("Failed", "Canceled", "TimedOut"):
        raise RuntimeError("원격 작업 실패. VM 실행 기록을 조사하세요")
    if view.get("executionState") != "Succeeded":
        return None
    if view.get("exitCode") != 0:
        raise RuntimeError("원격 작업 종료 코드 불일치")
    output = json.loads(view["output"].strip())
    if output.get("status") != "ok" or output.get("incident") != config["incident"]:
        raise RuntimeError("원격 결과 불일치")
    return output


def handler(event, context):
    incident, mode = event["incident"], event["mode"]
    if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", incident) or mode not in ("prepare", "cutover", "start_app"):
        raise ValueError("incident 또는 mode 불일치")
    workload_user = event.get("source_workload_user", "petclinic")
    if workload_user not in ("petclinic", "petclinic_app"):
        raise ValueError("source_workload_user 불일치")
    request = dict(event)
    if mode == "prepare":
        if "backup" not in request:
            request["backup"] = network_snapshot()
        claim = {"incident": incident, "mode": "claim", "backup": request["backup"]}
        if remote_job(claim) is None:
            return {"status": "pending", "request": request}
        if remote_job({"incident": incident, "mode": "quiesce"}) is None:
            return {"status": "pending", "request": request}
        # VM 전역 잠금·원본 SG 백업이 성공한 뒤에만 AWS를 변경한다.
        if "network" not in request:
            request["network"] = fence(request["backup"])
        config = {"incident": incident, "mode": mode, "network": request["network"],
                  "source_workload_user": workload_user}
    elif mode == "cutover":
        config = {"incident": incident, "mode": mode, "approval": request.get("approval")}
    else:
        config = {"incident": incident, "mode": mode, "handoff_id": request["handoff_id"]}
    output = remote_job(config)
    if output is None:
        return {"status": "pending", "request": request}
    evidence = {"observed_at": output["observed_at"], "network": output.get("network", {}), "remote": output}
    return {"status": "done", "request": request, "evidence_sha256": digest(evidence), "evidence": evidence}
