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

# 웹 배포 대상이 바뀌어도 APP은 같은 SSM 경로에서 새 버킷명과 배포 ID를 읽을 수 있다.
resource "aws_ssm_parameter" "web_deploy" {
  name  = "/petclinic/prod/web-deploy"
  type  = "String"
  value = jsonencode(local.web_deploy)
}

resource "aws_iam_role_policy" "github_web_deploy" {
  # 역할 이름을 주면 기존 APP 역할에 정책 한 개를 붙인다. 비워 두면 정책을 만들지 않아 APP 연결을 나중에 할 수 있다.
  count = var.web_deploy_role_name == null ? 0 : 1
  role  = var.web_deploy_role_name
  name  = "petclinic-prod-web-deploy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # 배포 대상을 찾으려면 위에서 만든 SSM 항목 하나만 읽으면 된다.
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = aws_ssm_parameter.web_deploy.arn
      },
      # 파일 목록 조회 권한은 버킷 자체에 주어야 배포 도구가 기존 파일을 확인할 수 있다.
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}"
      },
      # 파일 읽기·업로드 권한은 버킷 안의 파일(/*)에 따로 주어야 새 웹 파일을 올릴 수 있다.
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "arn:aws:s3:::${module.cloudfront.static_bucket_name}/*"
      },
      # 업로드 후 사용자에게 새 파일이 보이도록 이 배포의 캐시를 비우고 완료 여부를 조회한다.
      {
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = "arn:aws:cloudfront::${var.aws_account_id}:distribution/${module.cloudfront.cloudfront_distribution_id}"
      }
    ]
  })
}
