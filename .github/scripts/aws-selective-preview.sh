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
if ! terraform -chdir=infra/envs/aws-prod plan -destroy -json -input=false -lock-timeout=90s \
    "-var-file=$work/inputs.tfvars" "${args[@]}" > "$work/events" 2> "$work/errors"; then
  echo '계획 생성 실패. 보존 대상의 삭제 여부를 판정할 수 없습니다.' >> "$GITHUB_STEP_SUMMARY"
  exit 1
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
} >> "$GITHUB_STEP_SUMMARY"
[[ "$outside" == 0 ]]
