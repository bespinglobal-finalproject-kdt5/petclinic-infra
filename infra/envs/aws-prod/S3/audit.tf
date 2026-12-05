# CloudTrail 전용 버킷. 관리 이벤트, S3 쓰기, 지정한 Terraform 파일 읽기를 기록한다.
# 잠금 모드는 코드에 넣지 않는다. 설명은 Notion에만 둔다.

#################### Account data ####################

data "aws_caller_identity" "current" {} # 현재 계정 ID를 읽어 버킷 이름과 정책 ARN에 쓴다.
data "aws_partition" "current" {}       # aws/aws-cn 등 파티션을 읽어 트레일 ARN을 만든다.
data "aws_region" "current" {}          # 이 모듈이 돌아가는 리전을 읽어 트레일 ARN을 만든다.

locals {
  audit_tags     = { project = "petclinic", environment = "prod", component = "audit-lock" }                                                                                           # 감사 잠금 버킷 공통 태그.
  audit_bucket   = "petclinic-prod-audit-cloudtrail-${data.aws_caller_identity.current.account_id}"                                                                                    # 전역 유일을 위해 계정 ID를 붙인 CloudTrail 잠금 버킷 이름. S3 이름은 소문자만 허용한다.
  mgmt_trail     = "petclinic-prod-management-events"                                                                                                                                  # 콘솔·API 설정 변경 트레일 이름.
  data_trail     = "petclinic-prod-s3-write-events"                                                                                                                                    # S3 Write 데이터 이벤트 트레일 이름.
  mgmt_trail_arn = "arn:${data.aws_partition.current.partition}:cloudtrail:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:trail/${local.mgmt_trail}" # 관리 이벤트 트레일 ARN.
  data_trail_arn = "arn:${data.aws_partition.current.partition}:cloudtrail:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:trail/${local.data_trail}" # S3 Write 트레일 ARN.
}

#################### CloudTrail bucket ####################

resource "aws_s3_bucket" "audit_lock" {
  bucket              = local.audit_bucket                                     # cloudtrail-mgmt/ 와 cloudtrail-data/ 만 담는 버킷.
  force_destroy       = false                                                  # 객체가 있으면 Terraform으로 버킷을 지우지 않는다.
  object_lock_enabled = false                                                  # 잠금 모드는 켜지 않는다. 컴플라이언스 설명은 Notion에만 둔다.
  tags                = merge(local.audit_tags, { Name = local.audit_bucket }) # Name 태그를 버킷 이름과 맞춘다.
}

resource "aws_s3_bucket_versioning" "audit_lock" {
  bucket = aws_s3_bucket.audit_lock.id # 이 버킷의 버전 관리를 켠다.
  versioning_configuration {
    status = "Enabled" # 덮어써도 이전 버전을 남긴다.
  }
}

resource "aws_s3_bucket_public_access_block" "audit_lock" {
  bucket                  = aws_s3_bucket.audit_lock.id # 잠금 버킷에 적용한다.
  block_public_acls       = true                        # 새 퍼블릭 ACL을 막는다.
  block_public_policy     = true                        # 퍼블릭을 허용하는 버킷 정책을 막는다.
  ignore_public_acls      = true                        # 이미 있는 퍼블릭 ACL도 무시한다.
  restrict_public_buckets = true                        # 퍼블릭·교차 계정 퍼블릭 접근을 막는다.
}

resource "aws_s3_bucket_ownership_controls" "audit_lock" {
  bucket = aws_s3_bucket.audit_lock.id # 잠금 버킷의 객체 소유 규칙을 정한다.
  rule {
    object_ownership = "BucketOwnerEnforced" # ACL 없이 버킷 소유자가 객체를 갖게 한다.
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "audit_lock" {
  bucket = aws_s3_bucket.audit_lock.id # 잠금 버킷 기본 암호화를 설정한다.
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3(AES256)로 객체를 암호화한다.
    }
    bucket_key_enabled = true # 버킷 키를 써서 암호화 호출을 줄인다.
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "audit_lock" {
  bucket = aws_s3_bucket.audit_lock.id # 365일이 지난 CloudTrail 객체를 지운다.

  rule {
    id     = "expire-audit-after-365-days" # CloudTrail 로그만 365일 보관한다.
    status = "Enabled"                     # 이 수명주기 규칙을 켠다.

    filter {} # cloudtrail-mgmt/ 와 cloudtrail-data/ 전부.

    expiration {
      days = 365 # 현재 버전을 올린 지 365일 뒤에 만료한다.
    }

    noncurrent_version_expiration {
      noncurrent_days = 1 # 보존이 끝난 이전 버전은 비현재가 된 다음 날 지운다.
    }
  }
}

#################### CloudTrail bucket policy ####################

data "aws_iam_policy_document" "audit_lock" {
  statement {
    sid    = "AWSCloudTrailAclCheck" # CloudTrail이 버킷 ACL을 확인하는 권한.
    effect = "Allow"
    principals {
      type        = "Service"                    # 주체는 AWS 서비스다.
      identifiers = ["cloudtrail.amazonaws.com"] # CloudTrail 서비스만 허용한다.
    }
    actions   = ["s3:GetBucketAcl"]            # 업로드 전 버킷 ACL 조회.
    resources = [aws_s3_bucket.audit_lock.arn] # 이 버킷 자체에만 적용한다.
    condition {
      test     = "StringEquals" # 조건 값이 같을 때만 허용한다.
      variable = "aws:SourceArn"
      values   = [local.mgmt_trail_arn, local.data_trail_arn] # 관리 이벤트 트레일과 S3 Write 트레일만.
    }
  }

  statement {
    sid    = "AWSCloudTrailWriteMgmt" # 관리 이벤트를 cloudtrail-mgmt/ 에 넣는다.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    actions   = ["s3:PutObject"]                                                                                             # 로그 파일 업로드.
    resources = ["${aws_s3_bucket.audit_lock.arn}/cloudtrail-mgmt/AWSLogs/${data.aws_caller_identity.current.account_id}/*"] # 관리 이벤트 접두만.
    condition {
      test     = "StringEquals"         # 조건 값이 같을 때만 허용한다.
      variable = "aws:SourceArn"        # 요청을 보낸 트레일.
      values   = [local.mgmt_trail_arn] # 관리 이벤트 트레일만.
    }
  }

  statement {
    sid    = "AWSCloudTrailWriteData" # S3 Write 이벤트를 cloudtrail-data/ 에 넣는다.
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    actions   = ["s3:PutObject"]                                                                                             # 로그 파일 업로드.
    resources = ["${aws_s3_bucket.audit_lock.arn}/cloudtrail-data/AWSLogs/${data.aws_caller_identity.current.account_id}/*"] # S3 Write 접두만.
    condition {
      test     = "StringEquals"         # 조건 값이 같을 때만 허용한다.
      variable = "aws:SourceArn"        # 요청을 보낸 트레일.
      values   = [local.data_trail_arn] # S3 Write 트레일만.
    }
  }
}

resource "aws_s3_bucket_policy" "audit_lock" {
  bucket = aws_s3_bucket.audit_lock.id                  # 잠금 버킷에 정책을 붙인다.
  policy = data.aws_iam_policy_document.audit_lock.json # 두 트레일만 쓰게 한 정책.
  depends_on = [
    aws_s3_bucket_public_access_block.audit_lock, # 퍼블릭 차단이 먼저 적용되게 한다.
    aws_s3_bucket_ownership_controls.audit_lock,  # 소유권 설정이 먼저 끝나게 한다.
  ]
}

#################### CloudTrail trails ####################

resource "aws_cloudtrail" "management" {
  name                          = local.mgmt_trail            # 콘솔·API 설정 변경 트레일.
  s3_bucket_name                = aws_s3_bucket.audit_lock.id # 감사 잠금 버킷.
  s3_key_prefix                 = "cloudtrail-mgmt"           # 관리 이벤트 접두.
  enable_logging                = true                        # 트레일 기록을 켠다.
  enable_log_file_validation    = true                        # 로그 파일 변조 검증을 켠다.
  include_global_service_events = true                        # IAM 등 글로벌 서비스 이벤트를 포함한다.
  is_multi_region_trail         = true                        # 모든 리전 이벤트를 한 트레일로 모은다.
  is_organization_trail         = false                       # Organizations 전체 트레일은 쓰지 않는다.

  advanced_event_selector {
    name = "Management events" # 관리 이벤트만 고른다.
    field_selector {
      field  = "eventCategory"
      equals = ["Management"] # 데이터 이벤트는 아래 트레일이 맡는다.
    }
  }

  tags       = merge(local.audit_tags, { Name = local.mgmt_trail }) # 트레일 이름과 같은 Name 태그.
  depends_on = [aws_s3_bucket_policy.audit_lock]                    # 버킷 정책이 붙은 뒤에 트레일을 만든다.
}

resource "aws_cloudtrail" "s3_write" {
  # 기존 이름과 관리 주소를 유지해 읽기 기록 추가만으로 트레일을 교체하지 않는다.
  name                          = local.data_trail            # S3 객체 쓰기 감사 트레일.
  s3_bucket_name                = aws_s3_bucket.audit_lock.id # 같은 잠금 버킷.
  s3_key_prefix                 = "cloudtrail-data"           # S3 Write 접두.
  enable_logging                = true                        # 트레일 기록을 켠다.
  enable_log_file_validation    = true                        # 로그 파일 변조 검증을 켠다.
  include_global_service_events = true                        # 다중 리전 트레일의 필수 옵션. 실제 수집은 아래 Data 선택자로 제한한다.
  is_multi_region_trail         = true                        # 모든 리전의 S3 Write를 모은다.
  is_organization_trail         = false                       # Organizations 전체 트레일은 쓰지 않는다.

  advanced_event_selector {
    name = "S3 object writes" # S3 객체 쓰기만 고른다.
    field_selector {
      field  = "eventCategory"
      equals = ["Data"] # 관리 이벤트는 위 트레일이 맡는다.
    }
    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"] # S3 객체 데이터 이벤트만.
    }
    field_selector {
      field  = "readOnly"
      equals = ["false"] # 읽기는 빼고 Write만 남긴다.
    }
    field_selector {
      field           = "resources.ARN"
      not_starts_with = ["${aws_s3_bucket.audit_lock.arn}/"] # 잠금 버킷에 로그를 넣는 이벤트는 제외한다.
    }
  }

  # 쓰기만 기록하면 팀원이 state나 tfvars를 내려받은 사실은 남지 않는다.
  # 별도 선택자를 추가해 기존 쓰기 기록은 유지하고 지정한 파일의 다운로드만 수집한다.
  advanced_event_selector {
    name = "Terraform state and tfvars reads"
    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }
    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"]
    }
    field_selector {
      field  = "eventName"
      equals = ["GetObject"]
    }
    field_selector {
      field = "resources.ARN"
      # 버킷 전체의 읽기를 수집하지 않도록 파일 ARN을 정확히 일치시킨다.
      equals = var.terraform_audit_object_arns
    }
  }

  tags       = merge(local.audit_tags, { Name = local.data_trail }) # 트레일 이름과 같은 Name 태그.
  depends_on = [aws_s3_bucket_policy.audit_lock]                    # 버킷 정책이 붙은 뒤에 트레일을 만든다.
}
