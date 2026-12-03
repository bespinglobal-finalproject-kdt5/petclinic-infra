#!/usr/bin/env bash
set -euo pipefail

root=$1
summary=$2
umask 077
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

: "${TF_VARS:?Terraform input secret is empty}"
printf '%s\n' "$TF_VARS" > "$work/ci.tfvars"
unset TF_VARS

plan_file=()
if [[ "$root" == infra/envs/aws-prod ]]; then
  plan_file=("-out=$work/edge-review.tfplan" "-var=serve_spa_from_s3=true")
fi

status=0
terraform -chdir="$root" plan -json -input=false -lock-timeout=60s -detailed-exitcode \
  -var-file="$work/ci.tfvars" "${plan_file[@]}" > "$work/events" 2> "$work/stderr" || status=$?
case "$status" in
  0|2)
    # UI events contain resource addresses and actions, separate from attribute values.
    jq -rs '
      if any(.[]; .type == "change_summary") then
        (.[] | select(.type == "planned_change") | [.change.action, .change.resource.addr] | @tsv),
        (.[] | select(.type == "change_summary") | .changes |
          "Add \(.add), change \(.change), remove \(.remove)")
      else error("Missing Terraform change summary") end
    ' "$work/events" > "$summary"
    cat "$summary" >> "$GITHUB_STEP_SUMMARY"
    if [[ "$root" == infra/envs/aws-prod ]]; then
      terraform -chdir="$root" show -json "$work/edge-review.tfplan" \
        | python3 .github/scripts/edge-plan-review.py | tee -a "$GITHUB_STEP_SUMMARY"
    fi
    # EC2를 교체할 때도 기존 서버 한 대가 삭제 건수에 잡힌다.
    # 운영 Plan에 삭제가 하나라도 있으면 PR 검사를 실패시켜 어떤 자원이 사라지는지 먼저 확인하게 한다.
    if [[ "$root" == infra/envs/aws-prod ]]; then
      removals=$(jq -r 'select(.type == "change_summary") | .changes.remove' "$work/events")
      if [[ "$removals" != "0" ]]; then
        echo "::error::The AWS plan deletes or replaces resources. Review the addresses in the plan summary."
        exit 1
      fi
    fi
    ;;
  *)
    # HCL parser diagnostics can quote the input line, including credentials.
    echo "::error::Terraform plan failed. Check the categories below or reproduce privately."
    jq -r 'select(.type == "diagnostic") | .diagnostic |
      if ((.range.filename // "") | endswith("ci.tfvars")) then
        "Check tfvars syntax or value at line \(.range.start.line)."
      elif (.summary | test("required variable"; "i")) then "Missing required input variable."
      elif ((.summary + " " + .detail) | test("AccessDenied|not authorized|AuthorizationFailed|UnauthorizedOperation"; "i")) then
        # AWS SDK errors sometimes name only the service and API operation.
        if (.summary | test("state lock"; "i")) then "State lock error." else empty end,
        (([.summary, .detail] | join(" ")) as $message |
        ([$message | scan("(?i)(?:perform(?: the following| the)? action|perform):? +[\\x22\\x27]?([a-z0-9-]+:[A-Za-z][A-Za-z0-9]+)\\b") | .[0]] | unique) as $actions |
        ([$message | scan("operation error ([A-Za-z0-9 -]{1,45}): ([A-Za-z][A-Za-z0-9]{1,80}),") | join(" ")] | unique) as $operations |
        if ($actions | length) > 0 then
          $actions[] | "Cloud provider denied IAM action: \(.)"
        elif ($operations | length) > 0 then
          $operations[] | "Cloud provider denied API operation: \(.)"
        else "Cloud provider or backend denied access." end)
      elif (.summary | test("lock"; "i")) then "State lock error."
      else "Terraform configuration, state or provider error." end
    ' "$work/events" | sort -u
    exit "$status"
    ;;
esac
