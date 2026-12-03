# The retained state owns the log group used by the cluster and audit subscription.
data "aws_cloudwatch_log_group" "retained" {
  name = "/aws/eks/${var.cluster_name}/cluster"
}

locals {
  cluster_log_group_name = data.aws_cloudwatch_log_group.retained.name
}
