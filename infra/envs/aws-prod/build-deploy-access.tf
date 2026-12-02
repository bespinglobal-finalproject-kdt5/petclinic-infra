# 빌드 서버(petclinic-prod-build-server)에서 액세스 키 없이 S3 정적 업로드 + CloudFront 캐시 무효화만 최소 권한으로 허용
resource "aws_iam_role_policy" "build_static_deploy" {
  name = "petclinic-prod-build-static-deploy"
  role = module.seoul_vpc2.build_role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "AllowStaticBucketList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}"
      },
      {
        Sid    = "AllowStaticObjectSync"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject"
        ]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}/*"
      },
      {
        Sid      = "AllowCloudFrontInvalidation"
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = "arn:aws:cloudfront::${var.aws_account_id}:distribution/${module.cloudfront.cloudfront_distribution_id}"
      }
    ]
  })
}

# APP reads this non-secret deployment configuration after assuming its OIDC role.
resource "aws_ssm_parameter" "web_deploy" {
  name  = "/petclinic/prod/web-deploy"
  type  = "String"
  value = jsonencode(local.web_deploy)
}

variable "web_deploy_role_name" {
  description = "Existing GitHub OIDC role name. Set to grant APP its upload and configuration-read permissions."
  type        = string
  default     = null
}

resource "aws_iam_role_policy" "github_web_deploy" {
  count = var.web_deploy_role_name == null ? 0 : 1
  role  = var.web_deploy_role_name
  name  = "petclinic-prod-web-deploy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = aws_ssm_parameter.web_deploy.arn
      },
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
