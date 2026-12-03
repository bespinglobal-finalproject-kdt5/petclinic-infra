resource "aws_iam_role" "web_deploy" {
  count = var.web_deploy_identity == null ? 0 : 1
  name  = var.web_deploy_identity.name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = var.web_deploy_identity.oidc_subject
        }
      }
    }]
  })
}

output "web_deploy_role_arn" {
  value = one(aws_iam_role.web_deploy[*].arn)
}
