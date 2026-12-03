#!/usr/bin/env bash
# Split a downloaded snapshot on local disk. The working directory has no remote backend.
set -euo pipefail
umask 077
if [[ $# != 2 ]]; then
  echo "Usage: $0 source.tfstate NEW-private-directory" >&2
  exit 2
fi
source_state=$(realpath "$1")
mkdir -m 700 -- "$2"
cd -- "$2"
export TF_DATA_DIR="$PWD/.terraform"
unset TF_WORKSPACE TF_CLI_ARGS TF_CLI_ARGS_state TF_CLI_ARGS_init TF_CLI_CONFIG_FILE
jq -e '.version == 4 and (.resources | length > 0)' "$source_state" >/dev/null
cp -- "$source_state" retained.tfstate

move_local() {
  terraform state mv -state="$1.tfstate" -state-out="$2.tfstate" "$3" "$4"
}

# All EKS resources travel together, except the retained control-plane log group.
move_local retained rebuild module.eks module.eks
log_group=module.eks.aws_cloudwatch_log_group.cluster
move_local rebuild retained "$log_group" "$log_group"

for rule in management_api rds_from_eks; do
  address="module.connectivity.aws_vpc_security_group_ingress_rule.$rule"
  move_local retained rebuild "$address" "$address"
done
move_local retained rebuild module.seoul_vpc1.aws_vpc_security_group_ingress_rule.rds aws_vpc_security_group_ingress_rule.rds
for resource in aws_instance.build aws_eip.build; do
  move_local retained rebuild "module.seoul_vpc2.module.server.$resource" "$resource"
done

# Compare actual instance identities, including counts for repeated IDs, before and after.
identities() {
  jq -c -s '[.[] | .resources[] | select(.mode == "managed") | . as $r |
      .instances[] | [$r.provider, $r.type, .index_key, .attributes.id, .deposed]] | sort' "$@"
}
diff -q <(identities "$source_state") <(identities retained.tfstate rebuild.tfstate)
printf 'Local snapshots written in %s\n' "$PWD"
