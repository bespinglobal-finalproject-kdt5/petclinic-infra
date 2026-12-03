resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/aws/eks/${var.cluster_name}/cluster" # 컨트롤 플레인 api·audit·authenticator가 모이는 로그 그룹.
  retention_in_days = 7                                      # CloudWatch에는 7일만 둔다. S3 복사는 archive.tf 구독이 바로 올린다.
}

locals {
  cluster_log_group_name = aws_cloudwatch_log_group.cluster.name
}
