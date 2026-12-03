#!/usr/bin/env bash
set -euo pipefail
umask 077
stage=${1:?Use prepare, destroy, dns, foundation or edge}
inputs=$(realpath -e "${2:?Supply the workload tfvars file}")
plan=$(realpath -m "${3:?Supply an unused plan file path}")
: "${STATE_BUCKET:?Specify the expected workload backend bucket}"
: "${AWS_ACCOUNT_ID:?Specify the expected deployment account ID}"
root="$(cd "$(dirname "$0")/../../infra/envs/aws-prod" && pwd)"
cd "$root"
[[ ! -e "$plan" ]] || { echo 'Choose an unused plan path.' >&2; exit 1; }
[[ $(aws sts get-caller-identity --query Account --output text) == "$AWS_ACCOUNT_ID" ]] || { echo 'Wrong AWS account.' >&2; exit 1; }
[[ $(terraform workspace show) == default ]] || { echo 'Expected the default workload workspace.' >&2; exit 1; }
jq -e --arg bucket "$STATE_BUCKET" '.backend.type == "s3" and .backend.config.bucket == $bucket and .backend.config.key == "petclinic/aws-prod/terraform.tfstate"' \
  "${TF_DATA_DIR:-.terraform}/terraform.tfstate" >/dev/null || { echo 'Initialize the expected service backend first.' >&2; exit 1; }

args=(-input=false -lock-timeout=5m "-var-file=$inputs" "-var=aws_account_id=$AWS_ACCOUNT_ID" "-out=$plan")
offline=(-var=cloudfront_enabled=false -var=eks_alb_arn=null -var=serve_static_from_s3=false -var=serve_spa_from_s3=false)
overrides=(cloudfront/teardown_override.tf S3/teardown_override.tf seoul-vpc1-service/teardown_override.tf)
case "$stage" in
  prepare|destroy)
    templates=(edge logs db)
    for i in "${!overrides[@]}"; do
      cmp -s "${overrides[i]}" "../../../ops/service-rebuild/${templates[i]}_override.tf.example" || { echo "Missing or different teardown override: ${overrides[i]}" >&2; exit 1; }
    done
    args+=("${offline[@]}")
    if [[ "$stage" == destroy ]]; then args+=(-destroy); fi
    ;;
  dns|foundation|edge)
    for file in "${overrides[@]}"; do
      [[ ! -e "$file" ]] || { echo "Remove teardown settings before rebuilding: $file" >&2; exit 1; }
    done
    if [[ "$stage" == dns ]]; then
      # 기존 서비스 state를 잘못 비운 뒤 같은 이름의 자원을 중복 생성하는 경우를 차단한다.
      aws s3api head-object --bucket "$STATE_BUCKET" --key petclinic/aws-prod/terraform.tfstate --expected-bucket-owner "$AWS_ACCOUNT_ID" >/dev/null
      terraform state pull | jq -e '.lineage != null and ([.resources[]? | select(.mode == "managed") | .instances[]?] | length == 0)' >/dev/null || { echo 'DNS stage expects the retained, empty workload state after completed destruction.' >&2; exit 1; }
      args+=(-target=module.cloudfront.aws_route53_zone.delegated)
    fi
    if [[ "$stage" == edge ]]; then
      args+=(-var=cloudfront_enabled=true -var=eks_alb_arn=null -var=serve_static_from_s3=true -var=serve_spa_from_s3=true)
    else
      args+=("${offline[@]}")
    fi
    ;;
  *) echo 'Unknown stage.' >&2; exit 2 ;;
esac

terraform plan "${args[@]}"
