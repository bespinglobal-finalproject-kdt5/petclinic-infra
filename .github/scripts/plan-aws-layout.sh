#!/usr/bin/env bash
set -euo pipefail
umask 077
bucket=${STATE_BUCKET:-petclinic-prod-tfstate-seoul}
summary=.github/scripts/terraform-plan-summary.sh

init_root() {
  terraform -chdir="$1" init -input=false -lockfile=readonly "-backend-config=bucket=$bucket"
}

case "${STATE_LAYOUT:-legacy}" in
  legacy)
    init_root infra/envs/aws-prod
    bash "$summary" infra/envs/aws-prod aws-plan.txt
    ;;
  split)
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    for name in retained rebuild; do
      aws s3api head-object --bucket "$bucket" --key "petclinic/aws-prod/$name.tfstate" >/dev/null
      init_root "infra/envs/aws-prod-$name"
    done
    bash "$summary" infra/envs/aws-prod-retained "$work/retained.txt"
    terraform -chdir=infra/envs/aws-prod-retained output -json rebuild_inputs |
      jq -e '{retained: .}' > "$work/retained.tfvars.json"
    bash "$summary" infra/envs/aws-prod-rebuild "$work/rebuild.txt" "-var-file=$work/retained.tfvars.json"
    {
      echo 'Retained'
      cat "$work/retained.txt"
      echo 'Rebuild'
      cat "$work/rebuild.txt"
    } > aws-plan.txt
    ;;
  *)
    echo "Unknown AWS_PROD_STATE_LAYOUT. Use legacy or split." >&2
    exit 1
    ;;
esac
