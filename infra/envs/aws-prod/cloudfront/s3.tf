locals {
  # S3 버킷 이름은 다른 계정과도 겹칠 수 있다. 고객이 고른 이름 하나를 버킷과 관련 설정에서 함께 쓴다.
  static_bucket_name = var.static_bucket_name
}

resource "aws_s3_bucket" "static" {
  bucket        = local.static_bucket_name
  force_destroy = var.web_bucket_force_destroy

  tags = merge(local.edge_tags, {
    Name = local.static_bucket_name
  })
}

# 외부 직접 접근 완전 차단 (CloudFront OAC를 통해서만 접근)
resource "aws_s3_bucket_public_access_block" "static" {
  bucket                  = aws_s3_bucket.static.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 잘못된 배포 시 즉시 롤백할 수 있도록 버전 관리 활성화
resource "aws_s3_bucket_versioning" "static" {
  bucket = aws_s3_bucket.static.id

  versioning_configuration {
    status = "Enabled"
  }
}

# 현재 버전은 항상 S3 Standard 유지, 구버전(30일 & 최근 3개 초과) 및 미완료 업로드(7일)만 자동 정리
resource "aws_s3_bucket_lifecycle_configuration" "static" {
  bucket = aws_s3_bucket.static.id

  rule {
    id     = "expire-old-deployments"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days           = 30
      newer_noncurrent_versions = 3
    }

    expiration {
      expired_object_delete_marker = true
    }
  }

  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.static]
}

resource "aws_cloudfront_origin_access_control" "static" {
  name                              = "${var.domain}-s3-oac"
  description                       = "OAC for ${local.static_bucket_name}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_iam_policy_document" "static_oac" {
  statement {
    sid     = "AllowCloudFrontServicePrincipalReadOnly"
    actions = ["s3:GetObject"]
    resources = [
      "${aws_s3_bucket.static.arn}/*"
    ]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.edge.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "static" {
  bucket = aws_s3_bucket.static.id
  policy = data.aws_iam_policy_document.static_oac.json

  depends_on = [aws_s3_bucket_public_access_block.static]
}
