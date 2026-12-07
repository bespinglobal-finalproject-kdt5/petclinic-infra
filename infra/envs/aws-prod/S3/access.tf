# CloudFront Standard Logs·WAF 원문·(준비된) ALB 액세스 로그용 S3. Grafana는 이 버킷을 읽지 않는다. 필요 시 Athena로 조회한다.

#################### CF / ALB access log S3 bucket ####################

locals {
  access_tags        = { project = "petclinic", environment = "prod", component = "access-logs" }  # 액세스 로그 버킷 공통 태그.
  access_bucket_name = "petclinic-prod-access-logs-${data.aws_caller_identity.current.account_id}" # CloudTrail 버킷과 이름을 분리한다.
}

resource "aws_s3_bucket" "access" {
  bucket        = local.access_bucket_name                                      # CF·ALB 액세스 로그를 둘 버킷.
  force_destroy = false                                                         # 객체가 있으면 Terraform으로 버킷을 지우지 않는다.
  tags          = merge(local.access_tags, { Name = local.access_bucket_name }) # Name 태그를 버킷 이름과 맞춘다.
}

resource "aws_s3_bucket_public_access_block" "access" {
  bucket                  = aws_s3_bucket.access.id # 이 액세스 로그 버킷에 적용한다.
  block_public_acls       = true                    # 새 퍼블릭 ACL을 막는다.
  block_public_policy     = true                    # 퍼블릭을 허용하는 버킷 정책을 막는다.
  ignore_public_acls      = true                    # 이미 있는 퍼블릭 ACL도 무시한다.
  restrict_public_buckets = true                    # 퍼블릭·교차 계정 퍼블릭 접근을 막는다.
}

resource "aws_s3_bucket_ownership_controls" "access" {
  bucket = aws_s3_bucket.access.id # 액세스 로그 버킷의 객체 소유 규칙을 정한다.
  rule {
    object_ownership = "BucketOwnerEnforced" # ACL 없이 버킷 소유자가 객체를 갖게 한다.
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "access" {
  bucket = aws_s3_bucket.access.id # 액세스 로그 버킷 기본 암호화를 설정한다.
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3(AES256)로 객체를 암호화한다.
    }
    bucket_key_enabled = true # 버킷 키를 써서 암호화 호출을 줄인다.
  }
}

data "aws_iam_policy_document" "access" {

  #################### ALB 배달 권한 ####################

  statement {
    sid    = "AWSLogDeliveryAclCheck" # ALB가 업로드 전 버킷 ACL을 확인하는 권한.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"] # ALB 로그 배달 서비스만 허용한다.
    }
    actions   = ["s3:GetBucketAcl"]        # 업로드 전 버킷 ACL 조회.
    resources = [aws_s3_bucket.access.arn] # 이 버킷 자체에만 적용한다.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id] # 우리 계정에서 온 배달만 허용한다.
    }
  }

  statement {
    sid    = "AWSLogDeliveryWriteALB" # ALB가 액세스 로그 파일을 넣는 권한.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"] # ALB 로그 배달 서비스만 허용한다.
    }
    actions   = ["s3:PutObject"]                                                                             # 로그 파일 업로드.
    resources = ["${aws_s3_bucket.access.arn}/alb/AWSLogs/${data.aws_caller_identity.current.account_id}/*"] # alb/ 접두 아래만 허용한다.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id] # 우리 계정에서 온 배달만 허용한다.
    }
  }

  #################### CloudFront 배달 권한 ####################

  statement {
    sid    = "AWSLogDeliveryWriteCloudFront" # CloudFront가 액세스 로그 파일을 넣는 권한.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"] # CloudFront 표준 로그 배달 서비스만 허용한다.
    }
    actions   = ["s3:PutObject"]                             # 로그 파일 업로드.
    resources = ["${aws_s3_bucket.access.arn}/cloudfront/*"] # cloudfront/ 접두 아래만 허용한다.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id] # 우리 계정에서 온 배달만 허용한다.
    }
  }

  statement {
    sid    = "AWSLogDeliveryAclCheckCloudFront" # CloudFront가 업로드 전 버킷을 확인하는 권한.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"] # CloudFront 표준 로그 배달 서비스만 허용한다.
    }
    actions   = ["s3:GetBucketAcl", "s3:ListBucket"] # ACL 조회와 버킷 나열.
    resources = [aws_s3_bucket.access.arn]           # 이 버킷 자체에만 적용한다.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id] # 우리 계정에서 온 배달만 허용한다.
    }
  }
}

resource "aws_s3_bucket_policy" "access" {
  bucket = aws_s3_bucket.access.id                  # 액세스 로그 버킷에 정책을 붙인다.
  policy = data.aws_iam_policy_document.access.json # 위에서 만든 ALB·CloudFront 배달 정책 JSON.
  depends_on = [
    aws_s3_bucket_public_access_block.access, # 퍼블릭 차단이 먼저 적용되게 한다.
    aws_s3_bucket_ownership_controls.access,  # 소유권 설정이 먼저 끝나게 한다.
  ]
}

# 표: Standard Logs·WAF 원문 보관 90일. Grafana가 아니라 S3 창고만 해당한다.
resource "aws_s3_bucket_lifecycle_configuration" "access" {
  bucket = aws_s3_bucket.access.id

  rule {
    id     = "expire-cloudfront-after-90-days"
    status = "Enabled"
    filter {
      prefix = "cloudfront/"
    }
    expiration {
      days = 90
    }
  }

  rule {
    id     = "expire-waf-after-90-days"
    status = "Enabled"
    filter {
      prefix = "waf/"
    }
    expiration {
      days = 90
    }
  }
}
