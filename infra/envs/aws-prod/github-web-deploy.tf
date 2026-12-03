# 역할과 OIDC 신뢰 설정은 서비스 외부에서 유지한다. 여기서는 현재 배포 대상에 대한 권한만 관리한다.
variable "github_web_deploy_role_name" {
  description = "Existing role used by the petclinic-app s3-deploy environment."
  type        = string
  default     = null
}

resource "aws_iam_role_policy" "github_web_deploy" {
  count = var.github_web_deploy_role_name == null ? 0 : 1
  role  = var.github_web_deploy_role_name
  name  = "petclinic-web-release-target"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = "arn:aws:cloudfront::${var.aws_account_id}:distribution/${module.cloudfront.cloudfront_distribution_id}"
      }
    ]
  })
}
