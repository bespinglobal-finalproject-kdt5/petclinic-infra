# 표 6행 WAF BLOCK 원문. Grafana가 아니라 서울 액세스 로그 S3에만 둔다.
# 직접 S3로 붙이려면 버킷 이름이 aws-waf-logs- 여야 한다. 지금 버킷은 petclinic-prod-access-logs- 라서
# CloudFront WAF가 있는 us-east-1 Firehose가 같은 버킷 waf/ 접두로 넣는다.

data "aws_iam_policy_document" "waf_firehose_assume" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "waf_firehose" {
  name               = "petclinic-prod-waf-logs-firehose"
  assume_role_policy = data.aws_iam_policy_document.waf_firehose_assume.json
}

data "aws_iam_policy_document" "waf_firehose_s3" {
  statement {
    effect = "Allow"
    actions = [
      "s3:GetBucketLocation",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
    ]
    resources = [var.access_log_bucket_arn]
  }

  statement {
    effect = "Allow"
    actions = [
      "s3:AbortMultipartUpload",
      "s3:GetObject",
      "s3:PutObject",
    ]
    resources = ["${var.access_log_bucket_arn}/waf/*"]
  }
}

resource "aws_iam_role_policy" "waf_firehose_s3" {
  name   = "s3-waf"
  role   = aws_iam_role.waf_firehose.id
  policy = data.aws_iam_policy_document.waf_firehose_s3.json
}

# WAF가 목적지로 쓰려면 스트림 이름이 aws-waf-logs- 로 시작해야 한다.
resource "aws_kinesis_firehose_delivery_stream" "waf" {
  region      = "us-east-1"
  name        = "aws-waf-logs-petclinic-prod-edge"
  destination = "extended_s3"

  extended_s3_configuration {
    role_arn           = aws_iam_role.waf_firehose.arn
    bucket_arn         = var.access_log_bucket_arn
    prefix             = "waf/"
    compression_format = "GZIP"
    buffering_size     = 5
    buffering_interval = 300
  }

  depends_on = [aws_iam_role_policy.waf_firehose_s3]
}

resource "aws_wafv2_web_acl_logging_configuration" "edge" {
  region                  = "us-east-1"
  resource_arn            = aws_wafv2_web_acl.edge.arn
  log_destination_configs = [aws_kinesis_firehose_delivery_stream.waf.arn]

  # 표는 BLOCK이지만 지금은 waf.tf 규칙이 Count라 BLOCK만 남기면 객체가 없다. 탐지 원문도 남긴다.
  logging_filter {
    default_behavior = "DROP"

    filter {
      behavior    = "KEEP"
      requirement = "MEETS_ANY"

      condition {
        action_condition {
          action = "BLOCK"
        }
      }

      condition {
        action_condition {
          action = "COUNT"
        }
      }
    }
  }
}
