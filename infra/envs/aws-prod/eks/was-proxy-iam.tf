# 현재 EKS OIDC Provider를 재사용해 이 ServiceAccount만 Role을 맡을 수 있게 한다.
resource "aws_iam_role" "was_proxy" {
  name = "${var.cluster_name}-was-proxy"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.cluster.arn }
      Condition = {
        StringEquals = {
          "${local.oidc_issuer}:aud" = "sts.amazonaws.com"
          "${local.oidc_issuer}:sub" = "system:serviceaccount:petclinic:was-proxy-iam"
        }
      }
    }]
  })
}

output "was_proxy_role_name" {
  value = aws_iam_role.was_proxy.name
}

output "was_proxy_role_arn" {
  value = aws_iam_role.was_proxy.arn
}