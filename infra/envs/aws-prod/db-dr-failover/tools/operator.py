"""입력·보고서 처리와 수동 데이터 비교 완료 신호 제출 도구."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

STATE_MACHINE = "arn:aws:states:us-east-1:723926525504:stateMachine:petclinic-db-failover"


def aws_json(args, *parts):
    command = [args.aws, "--region", "us-east-1", "--output", "json", "--no-cli-pager"]
    if args.profile:
        command += ["--profile", args.profile]
    result = subprocess.run(command + list(parts), capture_output=True, text=True, timeout=90)
    if result.returncode:
        raise SystemExit("AWS CLI 실패. 전환 요청을 재제출하기 전에 인증·실행 이력을 확인하세요")
    return json.loads(result.stdout)


def continue_execution(args):
    if aws_json(args, "sts", "get-caller-identity")["Account"] != "723926525504":
        raise SystemExit("AWS 계정 불일치")
    # 새 cutover 실행이 아니라 대기 중인 같은 실행으로 callback 승인 신호를 보낸다.
    stage = getattr(args, "stage", "comparison")
    payload = {"execution_arn": args.value, "decision": "approve"}
    if stage != "comparison":
        payload["stage"] = stage
    with Path(stage + "-decision.json").open("x", encoding="utf-8") as record:
        with tempfile.TemporaryDirectory(prefix="petclinic-dr-continue-") as directory:
            path = Path(directory) / "input.json"
            response_path = Path(directory) / "response.json"
            path.write_text(json.dumps(payload), encoding="utf-8")
            metadata = aws_json(args, "lambda", "invoke", "--function-name", "petclinic-db-failover-approval",
                                "--payload", "fileb://" + str(path), str(response_path))
            if metadata.get("FunctionError"):
                raise SystemExit("승인 함수 오류. 재제출 전 실행 상태와 Lambda 결과를 확인하세요")
            response = json.loads(response_path.read_text(encoding="utf-8"))
        json.dump(response, record, ensure_ascii=False, indent=2)
    print(json.dumps(response, ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("prepare-input", "execution-arn", "continue", "result"))
    parser.add_argument("value")
    parser.add_argument("--stage", choices=("comparison", "preflight", "app_start"), default="comparison")
    parser.add_argument("--source-workload-user", choices=("petclinic_app",), default="petclinic_app")
    parser.add_argument("--profile", help="생략하면 현재 AWS_PROFILE/기본 프로필 사용")
    parser.add_argument("--aws", default=shutil.which("aws") or "aws")
    args = parser.parse_args()
    if args.action == "prepare-input":
        if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", args.value):
            parser.error("사고번호 불일치")
    if args.action == "continue":
        prefix = STATE_MACHINE.replace(":stateMachine:", ":execution:") + ":"
        if not args.value.startswith(prefix) or not re.fullmatch(r"[A-Za-z0-9_-]{1,80}", args.value[len(prefix):]):
            parser.error("continue에는 대기 중인 같은 실행의 ARN을 입력하세요")
        continue_execution(args)
        return
    if args.action == "prepare-input":
        with Path("prepare.json").open("x") as file:
            json.dump({"incident": args.value, "mode": "prepare",
                       "source_workload_user": args.source_workload_user}, file, indent=2)
        return
    result = json.loads(Path(args.value).read_text())
    if args.action == "execution-arn":
        print(result["executionArn"])
        return
    if result.get("status") != "SUCCEEDED":
        raise SystemExit("상태 머신 SUCCEEDED가 아닙니다")
    output = json.loads(result["output"])
    if output.get("status") != "done":
        raise SystemExit("완료 결과가 아닙니다")
    print(json.dumps(output, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
