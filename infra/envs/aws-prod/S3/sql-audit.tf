# RDS DDL과 EKS kubectl audit 전용 버킷. CloudTrail 버킷과 분리한다.
# 잠금 모드는 코드에 넣지 않는다. EKS는 로그 그룹이 하나라 Lambda가 kube-apiserver-audit 스트림만 이 버킷으로 보낸다.

locals {
  sql_audit_bucket = "petclinic-prod-audit-${data.aws_caller_identity.current.account_id}"    # 계정 ID를 붙인 DDL·kubectl 감사 버킷 이름.
  sql_audit_tags   = { project = "petclinic", environment = "prod", component = "sql-audit" } # DDL 감사 버킷 공통 태그.
}

resource "aws_s3_bucket" "sql_audit" {
  bucket              = local.sql_audit_bucket                                         # pgaudit와 kubectl audit만 담는 버킷.
  force_destroy       = false                                                          # 객체가 있으면 Terraform으로 버킷을 지우지 않는다.
  object_lock_enabled = false                                                          # 잠금 모드는 켜지 않는다. 컴플라이언스 설명은 Notion에만 둔다.
  tags                = merge(local.sql_audit_tags, { Name = local.sql_audit_bucket }) # Name 태그를 버킷 이름과 맞춘다.
}

resource "aws_s3_bucket_versioning" "sql_audit" {
  bucket = aws_s3_bucket.sql_audit.id # 이 버킷의 버전 관리를 켠다.
  versioning_configuration {
    status = "Enabled" # 덮어써도 이전 버전을 남긴다.
  }
}

resource "aws_s3_bucket_public_access_block" "sql_audit" {
  bucket                  = aws_s3_bucket.sql_audit.id # DDL 감사 버킷에 적용한다.
  block_public_acls       = true                       # 새 퍼블릭 ACL을 막는다.
  block_public_policy     = true                       # 퍼블릭을 허용하는 버킷 정책을 막는다.
  ignore_public_acls      = true                       # 이미 있는 퍼블릭 ACL도 무시한다.
  restrict_public_buckets = true                       # 퍼블릭·교차 계정 퍼블릭 접근을 막는다.
}

resource "aws_s3_bucket_ownership_controls" "sql_audit" {
  bucket = aws_s3_bucket.sql_audit.id # 객체 소유 규칙을 정한다.
  rule {
    object_ownership = "BucketOwnerEnforced" # ACL 없이 버킷 소유자가 객체를 갖게 한다.
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "sql_audit" {
  bucket = aws_s3_bucket.sql_audit.id # 기본 암호화를 설정한다.
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3(AES256)로 객체를 암호화한다.
    }
    bucket_key_enabled = true # 버킷 키를 써서 암호화 호출을 줄인다.
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "sql_audit" {
  bucket = aws_s3_bucket.sql_audit.id # 365일이 지난 감사 객체를 지운다.

  rule {
    id     = "expire-sql-audit-after-365-days" # DDL 감사 보관 365일.
    status = "Enabled"                         # 이 수명주기 규칙을 켠다.

    filter {} # 이 버킷의 객체 전부.

    expiration {
      days = 365 # 현재 버전을 올린 지 365일 뒤에 만료한다.
    }

    noncurrent_version_expiration {
      noncurrent_days = 1 # 보존이 끝난 이전 버전은 비현재가 된 다음 날 지운다.
    }
  }
}

resource "aws_kinesis_firehose_delivery_stream" "pgaudit" {
  name        = "petclinic-prod-pgaudit-to-lock" # pgaudit 줄만 이 버킷으로 보내는 스트림.
  destination = "extended_s3"                    # 대상은 S3이다.

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose.arn   # 보관 버킷과 같은 Firehose 역할.
    bucket_arn         = aws_s3_bucket.sql_audit.arn # DDL 감사 잠금 버킷. CloudTrail 버킷이 아니다.
    prefix             = "pgaudit/"                  # DDL·권한 감사 접두.
    compression_format = "GZIP"                      # 객체를 gzip으로 넣는다.
    buffering_size     = 5                           # 5MB가 차면 올린다.
    buffering_interval = 300                         # 최대 300초마다 올린다.
  }

  tags = merge(local.sql_audit_tags, { Name = "petclinic-prod-pgaudit-to-lock" }) # 스트림 이름과 같은 Name 태그.
}

data "aws_iam_policy_document" "firehose_sql_audit" {
  statement {
    effect  = "Allow" # 이 Firehose가 DDL 감사 버킷에 쓰게 한다.
    actions = ["s3:AbortMultipartUpload", "s3:GetBucketLocation", "s3:GetObject", "s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:PutObject"]
    resources = [
      aws_s3_bucket.sql_audit.arn,                  # 버킷 위치와 목록.
      "${aws_s3_bucket.sql_audit.arn}/pgaudit/*",   # pgaudit 접두의 객체.
      "${aws_s3_bucket.sql_audit.arn}/eks-audit/*", # kubectl audit 접두의 객체.
    ]
  }
}

resource "aws_iam_role_policy" "firehose_sql_audit" {
  name   = "s3-sql-audit-pgaudit"                               # DDL 감사 버킷 쓰기 정책 이름.
  role   = aws_iam_role.firehose.id                             # 기존 Firehose 역할에 붙인다.
  policy = data.aws_iam_policy_document.firehose_sql_audit.json # pgaudit 접두 쓰기 권한.
}

resource "aws_kinesis_firehose_delivery_stream" "eks_audit" {
  name        = "petclinic-prod-eks-audit-to-lock" # kubectl audit만 이 버킷으로 보내는 스트림.
  destination = "extended_s3"                      # 대상은 S3이다.

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose.arn   # 보관 버킷과 같은 Firehose 역할.
    bucket_arn         = aws_s3_bucket.sql_audit.arn # DDL·kubectl 감사 잠금 버킷.
    prefix             = "eks-audit/"                # kubectl audit 접두.
    compression_format = "GZIP"                      # 객체를 gzip으로 넣는다.
    buffering_size     = 5                           # 5MB가 차면 올린다.
    buffering_interval = 300                         # 최대 300초마다 올린다.
  }

  tags = merge(local.sql_audit_tags, { Name = "petclinic-prod-eks-audit-to-lock" }) # 스트림 이름과 같은 Name 태그.
}

data "aws_iam_policy_document" "eks_split_assume" {
  statement {
    effect = "Allow" # Lambda 서비스가 이 역할을 맡게 한다.
    principals {
      type        = "Service"                # 주체는 AWS 서비스다.
      identifiers = ["lambda.amazonaws.com"] # Lambda만 허용한다.
    }
    actions = ["sts:AssumeRole"] # 역할 수임을 허용한다.
  }
}

resource "aws_iam_role" "eks_split" {
  name               = "petclinic-prod-eks-log-split" # 스트림을 나누는 Lambda 역할.
  assume_role_policy = data.aws_iam_policy_document.eks_split_assume.json
  tags               = merge(local.sql_audit_tags, { Name = "petclinic-prod-eks-log-split" })
}

resource "aws_iam_role_policy_attachment" "eks_split_logs" {
  role       = aws_iam_role.eks_split.name                                        # Lambda 역할에 붙인다.
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole" # 함수 자체 로그를 CloudWatch에 쓴다.
}

data "aws_iam_policy_document" "eks_split_firehose" {
  statement {
    effect  = "Allow" # Lambda가 두 Firehose에 레코드를 넣게 한다.
    actions = ["firehose:PutRecord", "firehose:PutRecordBatch"]
    resources = [
      aws_kinesis_firehose_delivery_stream.eks_audit.arn, # kubectl audit 잠금 버킷 스트림.
      aws_kinesis_firehose_delivery_stream.eks.arn,       # api·authenticator 보관 버킷 스트림.
    ]
  }
}

resource "aws_iam_role_policy" "eks_split_firehose" {
  name   = "put-firehose"            # 인라인 정책 이름.
  role   = aws_iam_role.eks_split.id # Lambda 역할에 붙인다.
  policy = data.aws_iam_policy_document.eks_split_firehose.json
}

data "archive_file" "eks_split" {
  type        = "zip"                                       # Lambda 배포 패키지.
  source_file = "${path.module}/functions/eks_log_split.py" # 스트림 이름을 보고 나누는 함수.
  output_path = "${path.module}/functions/eks_log_split.zip"
  # 로컬과 GitHub Actions가 같은 Python 파일로 동일한 ZIP 해시를 만들도록 파일 권한을 고정한다.
  output_file_mode = "0644"
}

locals {
  log_split_function_name = "petclinic-prod-eks-log-split"
  log_split_group_name    = "/aws/lambda/${local.log_split_function_name}"
}

data "aws_cloudwatch_log_groups" "log_split" {
  log_group_name_prefix = local.log_split_group_name
}

resource "aws_cloudwatch_log_group" "log_split" {
  name              = local.log_split_group_name
  retention_in_days = 7
}

resource "aws_lambda_function" "eks_split" {
  depends_on       = [aws_cloudwatch_log_group.log_split]
  function_name    = local.log_split_function_name # EKS 로그 그룹 구독이 호출하는 함수.
  role             = aws_iam_role.eks_split.arn    # Firehose에 넣을 역할.
  runtime          = "python3.12"                  # 배포 패키지의 파이썬.
  handler          = "eks_log_split.handler"       # 파일명.함수명.
  filename         = data.archive_file.eks_split.output_path
  source_code_hash = data.archive_file.eks_split.output_base64sha256 # 코드가 바뀌면 함수를 갱신한다.
  timeout          = 60                                              # 구독 묶음 하나를 처리할 시간.

  environment {
    variables = {
      AUDIT_FIREHOSE = aws_kinesis_firehose_delivery_stream.eks_audit.name # kube-apiserver-audit 목적지.
      OTHER_FIREHOSE = aws_kinesis_firehose_delivery_stream.eks.name       # 그 외 컨트롤 플레인 목적지.
    }
  }

  tags = merge(local.sql_audit_tags, { Name = "petclinic-prod-eks-log-split" })
}

resource "aws_lambda_permission" "eks_split" {
  statement_id  = "AllowEksControlPlaneLogs" # 이 로그 그룹만 함수를 호출하게 한다.
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.eks_split.function_name
  principal     = "logs.amazonaws.com" # CloudWatch Logs 서비스.
  source_arn    = "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:${var.eks_log_group_name}:*"
}

resource "aws_cloudwatch_log_subscription_filter" "pgaudit" {
  name            = "rds-pgaudit-to-sql-audit"                       # postgresql 로그 그룹의 두 번째 구독.
  log_group_name  = var.rds_log_group_name                           # 오류·슬로우와 같은 postgresql 그룹.
  filter_pattern  = "AUDIT"                                          # pgaudit가 남긴 AUDIT 줄만 통과시킨다.
  destination_arn = aws_kinesis_firehose_delivery_stream.pgaudit.arn # DDL 감사 버킷용 Firehose.
  role_arn        = aws_iam_role.logs_to_firehose.arn                # 구독이 Firehose에 넣을 때 맡는 역할.
  depends_on      = [aws_iam_role_policy.logs_to_firehose]           # 스트림 권한이 붙은 뒤에 구독을 만든다.
}
