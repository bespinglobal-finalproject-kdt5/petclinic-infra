#!/usr/bin/env bash
set -euo pipefail
umask 077

server=module.seoul_vpc2.module.server
case "${1:-}" in
  build) targets=("$server.aws_instance.build" "$server.aws_eip.build") ;;
  grafana) targets=("$server.aws_instance.grafana") ;;
  *) echo "Choose build or grafana." >&2; exit 1 ;;
esac

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
: "${TF_VARS:?AWS Terraform inputs are required}"
printf '%s\n' "$TF_VARS" > "$work/inputs.tfvars"
unset TF_VARS
args=()
for address in "${targets[@]}"; do
  args+=("-target=$address")
done

# JSON 원본에는 비밀번호가 담길 수 있다. 임시 폴더에서 읽고 요약에는 자원 주소만 쓴다.
echo "## $1 서버 선택 삭제 미리보기" >> "$GITHUB_STEP_SUMMARY"
prod=infra/envs/aws-prod
plan_root=$prod
preview_plan() {
  terraform -chdir="$plan_root" plan -destroy -json -input=false -lock-timeout=90s \
    "-var-file=$work/inputs.tfvars" "${args[@]}" > "$work/events" 2> "$work/errors"
}

# #82의 로그 그룹 주소 이전이 아직 적용되지 않았다면 서버만 고른 plan도 Terraform이 거부한다.
# 운영 state에 쓰지 않고, 잠긴 버전의 provider와 같은 커밋으로 만든 임시 사본에서만 이전 후의 결과를 계산한다.
if ! preview_plan; then
  if jq -es 'any(.[]; .diagnostic.summary? == "Moved resource instances excluded by targeting")' "$work/events" > /dev/null; then
    echo '**운영 직접 계획은 보류됐습니다. 아래는 #82 로그 그룹의 주소 이동을 임시 사본에 반영한 모의 결과입니다.**' | tee -a "$GITHUB_STEP_SUMMARY"
    echo '모의 계획을 완성하지 못하면 보존 여부는 미확인입니다.' >> "$GITHUB_STEP_SUMMARY"
    git archive HEAD infra | tar -x -C "$work"
    plan_root="$work/$prod"
    # 이 파일은 backend와 Terraform 버전 제약만 선언한다. 사본에 로컬 backend를 명시해야 운영 state가 격리된다.
    cat > "$plan_root/backend.tf" <<'LOCAL'
terraform {
  required_version = ">= 1.10, < 2.0"
  backend "local" { path = "terraform.tfstate" }
}
LOCAL
    terraform -chdir="$plan_root" init -input=false -lockfile=readonly \
      "-plugin-dir=$PWD/$prod/.terraform/providers" > "$work/local-init" 2>&1
    terraform -chdir="$prod" state pull > "$plan_root/terraform.tfstate"
    terraform -chdir="$plan_root" state mv \
      module.seoul_vpc1.aws_cloudwatch_log_group.postgresql \
      module.rds_cloud_log.aws_cloudwatch_log_group.postgresql > "$work/local-move" 2>&1
    preview_plan || { echo '임시 사본의 계획도 실패했습니다.' | tee -a "$GITHUB_STEP_SUMMARY"; exit 1; }
  else
    # 오류의 상세 본문에는 입력값이 들어갈 수 있어 원인 분류만 공개한다.
    jq -r 'select(.type == "diagnostic" and .diagnostic.severity == "error") | .diagnostic |
      if (.summary | test("moved resource"; "i")) then "운영 state에 아직 반영되지 않은 자원 주소 이동이 있어 선택 계획이 차단됐습니다."
      elif (.summary | test("state lock"; "i")) then "다른 실행이 state를 잠그고 있습니다."
      elif (.summary | test("cannot be destroyed"; "i")) then "선택 계획에 삭제 보호 자원이 포함됐습니다."
      elif ((.summary + .detail) | test("AccessDenied|UnauthorizedOperation"; "i")) then "Plan 역할이 필요한 AWS 정보를 읽을 수 없습니다."
      elif (.range.filename // "" | endswith("inputs.tfvars")) then "운영 입력 파일을 확인하세요."
      else "Terraform 구성 또는 provider 오류입니다." end' "$work/events" | sort -u | tee -a "$GITHUB_STEP_SUMMARY"
    echo '계획 생성 실패. 보존 대상의 삭제 여부를 판정할 수 없습니다.' | tee -a "$GITHUB_STEP_SUMMARY"
    exit 1
  fi
fi

# 자원별 삭제 목록과 Terraform 최종 집계가 일치해야 0건 또는 통과로 표시한다.
jq -es '
  [.[] | select(.type == "planned_change") | .change] as $changes |
  [.[] | select(.type == "change_summary") | .changes] as $totals |
  if ($totals | length) == 1 and $totals[0].operation == "plan" and
     $totals[0].add == 0 and $totals[0].change == 0 and
     all($changes[]; (.action == "delete" or .action == "read") and (.resource.addr | type == "string"))
  then [$changes[] | select(.action == "delete") | .resource.addr] as $deletes |
    if ($deletes | length) == $totals[0].remove then $deletes else error("Incomplete delete list") end
  else error("Incomplete or unexpected plan") end
' "$work/events" > "$work/deletes" || {
  echo '계획의 작업 종류 또는 집계가 예상과 달라 보존 여부를 판정할 수 없습니다.' >> "$GITHUB_STEP_SUMMARY"
  exit 1
}

allowed=$(printf '%s\n' "${targets[@]}" | jq -R . | jq -s .)
outside=$(jq --argjson allowed "$allowed" '. - $allowed | length' "$work/deletes")
{
  echo "| 삭제 예정 자원 | 선택 범위 |"
  echo "|---|---|"
  jq -r --argjson allowed "$allowed" '.[] as $r | "| `\($r)` | \(if $allowed | index($r) then "선택함" else "선택 밖" end) |"' "$work/deletes"
  if [[ $(jq 'length' "$work/deletes") == 0 ]]; then
    echo '| 삭제 예정 자원 없음 | — |'
  fi
  echo
  echo "**선택 밖 자원 삭제 예정 ${outside}건** (DB·DNS·인증서·S3·네트워크 포함)"
  echo
  echo "EC2가 삭제될 경우 연결된 루트 디스크도 함께 삭제됩니다. 이 실행은 계획만 조회했습니다."
} | tee -a "$GITHUB_STEP_SUMMARY"
[[ "$outside" == 0 ]]
