"""로컬 입력·보고서 처리만 수행한다. 클라우드를 호출하지 않는다."""
import argparse
import json
from pathlib import Path
import re
import sys


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("prepare-input", "execution-arn", "approval", "result"))
    parser.add_argument("value")
    parser.add_argument("--source-workload-user", choices=("petclinic", "petclinic_app"), default="petclinic")
    args = parser.parse_args()
    if args.action == "prepare-input":
        if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", args.value):
            parser.error("사고번호 불일치")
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
    if args.action == "approval":
        value = {"incident": output["request"]["incident"], "mode": "cutover", "approval": {
            "evidence_sha256": output["evidence_sha256"], "reviewed_by": "", "loss_assessment": "",
            "source_fence_evidence": "", "accept_data_loss_and_split_brain_risk": False}}
        with Path("cutover.json").open("x") as file:
            json.dump(value, file, ensure_ascii=False, indent=2)
        print("cutover.json 생성: ④ 판단 후 빈 승인 필드를 작성하세요")
    else:
        print(json.dumps(output, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
