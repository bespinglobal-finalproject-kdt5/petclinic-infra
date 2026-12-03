#!/usr/bin/env bash
set -euo pipefail
: "${1:?Usage: publish-web-target.sh OWNER/REPOSITORY}"
root="$(cd "$(dirname "$0")/../infra/envs/aws-prod" && pwd)"
target=$(terraform -chdir="$root" output -json web_deploy | jq -ce '
  {account_id, region, bucket, distribution_id}
  | select(all(.[]; type == "string" and length > 0))')
account=$(aws sts get-caller-identity --query Account --output text)
if [[ $(jq -r .account_id <<<"$target") != "$account" ]]; then
  echo 'AWS account does not match the selected Terraform state.' >&2
  exit 1
fi
# 하나의 GitHub 변수로 게시해 이전 버킷과 새 배포 ID가 섞이지 않게 한다.
gh variable set WEB_DEPLOY_TARGET --repo "$1" --env s3-deploy --body "$target"
