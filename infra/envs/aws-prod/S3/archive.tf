# 서울 관제 2번. RDS·EKS 컨트롤 플레인 로그는 CloudWatch Logs에 남고,
# Grafana EC2는 그 그룹을 직접 조회한다. S3는 점선 export 보관이고 Grafana에는 붙이지 않는다.

#################### CloudWatch archive S3 bucket ####################

locals {
  archive_tags        = { project = "petclinic", environment = "prod", component = "cw-archive" }  # 보관 버킷 공통 태그.
  archive_bucket_name = "petclinic-prod-cw-archive-${data.aws_caller_identity.current.account_id}" # CloudTrail·액세스 로그 버킷과 이름을 분리한다.
}

resource "aws_s3_bucket" "archive" {
  bucket        = local.archive_bucket_name                                       # CloudWatch Logs를 나중에 모아 둘 보관 버킷.
  force_destroy = false                                                           # 객체가 있으면 Terraform으로 버킷을 지우지 않는다.
  tags          = merge(local.archive_tags, { Name = local.archive_bucket_name }) # Name 태그를 버킷 이름과 맞춘다.
}

resource "aws_s3_bucket_public_access_block" "archive" {
  bucket                  = aws_s3_bucket.archive.id # 보관 버킷에 적용한다.
  block_public_acls       = true                     # 새 퍼블릭 ACL을 막는다.
  block_public_policy     = true                     # 퍼블릭을 허용하는 버킷 정책을 막는다.
  ignore_public_acls      = true                     # 이미 있는 퍼블릭 ACL도 무시한다.
  restrict_public_buckets = true                     # 퍼블릭·교차 계정 퍼블릭 접근을 막는다.
}

resource "aws_s3_bucket_ownership_controls" "archive" {
  bucket = aws_s3_bucket.archive.id # 보관 버킷의 객체 소유 규칙을 정한다.
  rule {
    object_ownership = "BucketOwnerEnforced" # ACL 없이 버킷 소유자가 객체를 갖게 한다.
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id # 보관 버킷 기본 암호화를 설정한다.
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3(AES256)로 객체를 암호화한다.
    }
    bucket_key_enabled = true # 버킷 키를 써서 암호화 호출을 줄인다.
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "archive" {
  bucket = aws_s3_bucket.archive.id # 접두별로 보관 기간을 다르게 둔다.

  rule {
    id     = "expire-eks-after-365-days" # EKS 컨트롤 플레인 보관은 1년이다.
    status = "Enabled"                   # 이 수명주기 규칙을 켠다.

    filter {
      prefix = "eks/" # Firehose가 eks/ 아래로 넣은 객체만 고른다.
    }

    expiration {
      days = 365 # 올린 지 365일이 지나면 삭제한다.
    }
  }

  rule {
    id     = "expire-rds-after-90-days" # RDS 에러·슬로우 보관은 90일이다.
    status = "Enabled"                  # 이 수명주기 규칙을 켠다.

    filter {
      prefix = "rds/" # Firehose가 rds/ 아래로 넣은 객체만 고른다.
    }

    expiration {
      days = 90 # 올린 지 90일이 지나면 삭제한다.
    }
  }
}

#################### Firehose : CloudWatch Logs to S3 ####################

data "aws_iam_policy_document" "firehose_assume" {
  statement {
    effect = "Allow" # Firehose 서비스가 이 역할을 맡게 한다.
    principals {
      type        = "Service"                  # 주체는 AWS 서비스다.
      identifiers = ["firehose.amazonaws.com"] # Kinesis Data Firehose만 허용한다.
    }
    actions = ["sts:AssumeRole"] # 역할 수임을 허용한다.
  }
}

resource "aws_iam_role" "firehose" {
  name               = "petclinic-prod-cw-archive-firehose"                                       # 보관 버킷에 쓰는 Firehose 역할.
  assume_role_policy = data.aws_iam_policy_document.firehose_assume.json                          # Firehose만 맡는 신뢰 정책.
  tags               = merge(local.archive_tags, { Name = "petclinic-prod-cw-archive-firehose" }) # 역할 이름과 같은 Name 태그.
}

data "aws_iam_policy_document" "firehose_s3" {
  statement {
    effect    = "Allow"                                                                                                                               # Firehose가 보관 버킷에 객체를 넣게 한다.
    actions   = ["s3:AbortMultipartUpload", "s3:GetBucketLocation", "s3:GetObject", "s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:PutObject"] # 로그 객체 업로드와 실패 업로드 취소.
    resources = [aws_s3_bucket.archive.arn, "${aws_s3_bucket.archive.arn}/*"]                                                                         # 버킷과 그 안의 객체.
  }
}

resource "aws_iam_role_policy" "firehose_s3" {
  name   = "s3-archive"                                  # 역할에 붙일 인라인 정책 이름.
  role   = aws_iam_role.firehose.id                      # Firehose 역할에 붙인다.
  policy = data.aws_iam_policy_document.firehose_s3.json # 위에서 만든 S3 쓰기 정책.
}

resource "aws_kinesis_firehose_delivery_stream" "eks" {
  name        = "petclinic-prod-eks-cw-to-s3" # EKS 컨트롤 플레인 로그를 S3로 보내는 스트림.
  destination = "extended_s3"                 # 대상은 S3이다.

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose.arn # 버킷에 쓸 역할.
    bucket_arn         = aws_s3_bucket.archive.arn # 보관 버킷.
    prefix             = "eks/"                    # EKS 로그 접두.
    compression_format = "GZIP"                    # 객체를 gzip으로 넣는다.
    buffering_size     = 5                         # 5MB가 차면 올린다.
    buffering_interval = 300                       # 최대 300초마다 올린다.
  }

  tags = merge(local.archive_tags, { Name = "petclinic-prod-eks-cw-to-s3" }) # 스트림 이름과 같은 Name 태그.
}

resource "aws_kinesis_firehose_delivery_stream" "rds" {
  name        = "petclinic-prod-rds-cw-to-s3" # RDS PostgreSQL 로그를 S3로 보내는 스트림.
  destination = "extended_s3"                 # 대상은 S3이다.

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose.arn # 버킷에 쓸 역할.
    bucket_arn         = aws_s3_bucket.archive.arn # 보관 버킷.
    prefix             = "rds/"                    # RDS 로그 접두.
    compression_format = "GZIP"                    # 객체를 gzip으로 넣는다.
    buffering_size     = 5                         # 5MB가 차면 올린다.
    buffering_interval = 300                       # 최대 300초마다 올린다.
  }

  tags = merge(local.archive_tags, { Name = "petclinic-prod-rds-cw-to-s3" }) # 스트림 이름과 같은 Name 태그.
}

data "aws_iam_policy_document" "logs_assume" {
  statement {
    effect = "Allow" # CloudWatch Logs가 Firehose로 넣기 위해 역할을 맡게 한다.
    principals {
      type        = "Service"              # 주체는 AWS 서비스다.
      identifiers = ["logs.amazonaws.com"] # CloudWatch Logs 서비스만 허용한다.
    }
    actions = ["sts:AssumeRole"] # 역할 수임을 허용한다.
    condition {
      test     = "StringEquals"                                # 조건 값이 같을 때만 맡긴다.
      variable = "aws:SourceAccount"                           # 요청이 나온 계정.
      values   = [data.aws_caller_identity.current.account_id] # 이 계정 로그 그룹에서 온 요청만 허용한다.
    }
  }
}

resource "aws_iam_role" "logs_to_firehose" {
  name               = "petclinic-prod-cw-logs-to-firehose"                                       # 구독 필터가 맡는 역할.
  assume_role_policy = data.aws_iam_policy_document.logs_assume.json                              # CloudWatch Logs만 맡는 신뢰 정책.
  tags               = merge(local.archive_tags, { Name = "petclinic-prod-cw-logs-to-firehose" }) # 역할 이름과 같은 Name 태그.
}

data "aws_iam_policy_document" "logs_to_firehose" {
  statement {
    effect  = "Allow"                                           # 구독 필터가 두 스트림에 레코드를 넣게 한다.
    actions = ["firehose:PutRecord", "firehose:PutRecordBatch"] # 구독 필터가 로그 한 건 또는 묶음을 스트림에 넣는다.
    resources = [
      aws_kinesis_firehose_delivery_stream.rds.arn,     # RDS 오류·슬로우 스트림.
      aws_kinesis_firehose_delivery_stream.pgaudit.arn, # pgaudit를 DDL 감사 버킷으로 보내는 스트림.
    ]
  }
}

resource "aws_iam_role_policy" "logs_to_firehose" {
  name   = "put-firehose"                                     # 인라인 정책 이름.
  role   = aws_iam_role.logs_to_firehose.id                   # CloudWatch Logs 역할에 붙인다.
  policy = data.aws_iam_policy_document.logs_to_firehose.json # 위에서 만든 Firehose 넣기 정책.
}

resource "aws_cloudwatch_log_subscription_filter" "eks" {
  name            = "eks-control-plane-split"         # EKS 로그 그룹을 Lambda로 보낸다.
  log_group_name  = var.eks_log_group_name            # /aws/eks/.../cluster 그룹.
  filter_pattern  = ""                                # 스트림을 나누려면 그룹 전체를 Lambda에 넘긴다.
  destination_arn = aws_lambda_function.eks_split.arn # 스트림 이름으로 audit만 잠금 버킷에 넣는 함수.
  depends_on      = [aws_lambda_permission.eks_split] # CloudWatch가 함수를 호출할 수 있게 된 뒤에 구독을 만든다.
}

resource "aws_cloudwatch_log_subscription_filter" "rds" {
  name            = "rds-postgresql-to-s3"                       # RDS 로그 그룹 구독 이름.
  log_group_name  = var.rds_log_group_name                       # RDS가 만든 postgresql 로그 그룹.
  filter_pattern  = "?ERROR ?FATAL ?duration"                    # 오류·데드락(ERROR)·1초 이상 슬로우(duration)만 S3로 보낸다. 일반 SQL은 제외한다.
  destination_arn = aws_kinesis_firehose_delivery_stream.rds.arn # RDS Firehose로 보낸다.
  role_arn        = aws_iam_role.logs_to_firehose.arn            # Firehose에 넣을 역할.
  depends_on      = [aws_iam_role_policy.logs_to_firehose]       # 권한이 붙은 뒤에 구독을 만든다.
}

#################### Grafana EC2 reads CloudWatch Logs ####################

data "aws_iam_policy_document" "grafana_logs" {
  statement {
    sid    = "ReadManagedLogGroups" # 관리 VPC Grafana EC2가 2번 로그 그룹을 조회하게 한다.
    effect = "Allow"                # 이 로그 그룹 조회를 허용한다.
    actions = [
      "logs:DescribeLogGroups",  # 데이터 소스에서 그룹 목록을 본다.
      "logs:DescribeLogStreams", # 스트림 목록을 본다.
      "logs:GetLogEvents",       # 로그 줄을 읽는다.
      "logs:FilterLogEvents",    # 필터로 줄을 찾는다.
      "logs:StartQuery",         # Logs Insights 쿼리를 시작한다.
      "logs:StopQuery",          # 쿼리를 멈춘다.
      "logs:GetQueryResults",    # 쿼리 결과를 가져온다.
    ]
    resources = [
      "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:${var.eks_log_group_name}",   # EKS 컨트롤 플레인 로그 그룹.
      "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:${var.eks_log_group_name}:*", # 그 그룹의 스트림.
      "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:${var.rds_log_group_name}",   # RDS postgresql 로그 그룹.
      "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:${var.rds_log_group_name}:*", # 그 그룹의 스트림.
    ]
  }

  statement {
    sid       = "DescribeLogGroupsForDatasource" # Grafana CloudWatch 데이터 소스가 그룹을 고를 때 리전 조회가 필요하다.
    effect    = "Allow"                          # 그룹 목록 조회를 허용한다.
    actions   = ["logs:DescribeLogGroups"]       # Grafana가 리전의 로그 그룹 이름을 고른다.
    resources = ["*"]                            # DescribeLogGroups는 그룹 ARN으로 한정되지 않는다.
  }
}

resource "aws_iam_role_policy" "grafana_logs" {
  name   = "cloudwatch-logs-lane2"                        # Grafana 역할에 붙일 정책 이름.
  role   = var.grafana_role_name                          # petclinic-prod-grafana EC2 인스턴스 역할.
  policy = data.aws_iam_policy_document.grafana_logs.json # 위 두 로그 그룹 조회 권한.
}
