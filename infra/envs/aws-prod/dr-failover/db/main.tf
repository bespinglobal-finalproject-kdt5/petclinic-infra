data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  function_name = "petclinic-db-failover"
  workflow_name = "petclinic-db-failover"
  zip_path      = "${path.module}/dist/db-failover.zip"
  workflow_arn  = "arn:aws:states:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:stateMachine:${local.workflow_name}"
  source_files  = ["lambda_function.py", "worker.py", "app_worker.py", "probe.py", "patch_start_dr.py", "verify_db_handoff.py"]
  build         = try(jsondecode(file("${path.module}/dist/build-manifest.json")), {})
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = var.log_retention_days
  tags              = { project = "petclinic", component = "db-dr" }
}

# 기존 실행 역할을 재사용하므로 Entra의 AWSIdentity subject를 새로 만들지 않는다.
# 기존 VM·Gateway 정책은 그대로 두고 검토된 DB 전용 권한만 별도로 관리한다.
resource "aws_iam_role_policy" "execution_extra" {
  name = "petclinic-db-failover-extra"
  role = var.execution_role_name
  # [변경] : DB Lambda의 추가 권한은 자신의 로그 기록으로만 제한한다.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # [변경] : SG 조회·삭제 기능 제거에 맞춰 해당 EC2 권한도 부여하지 않는다.
      {
        Sid      = "WriteDbFailoverLogsOnly"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.lambda.arn}:log-stream:*"
      }
    ]
  })
}

resource "aws_lambda_function" "db" {
  function_name    = local.function_name
  role             = var.execution_role_arn
  filename         = local.zip_path
  source_code_hash = try(filebase64sha256(local.zip_path), null)
  handler          = "lambda_function.handler"
  runtime          = "python3.12"
  timeout          = 180
  memory_size      = 256

  environment {
    variables = {
      AZURE_TENANT_ID = var.azure_tenant_id
      AZURE_CLIENT_ID = var.azure_client_id
      SOURCE_DB_HOST  = var.source_db_host
    }
  }

  lifecycle {
    # 노드 교체 동안 운영의 DB DR Lambda ZIP을 유지한다.
    ignore_changes = [source_code_hash]

    precondition {
      condition     = fileexists(local.zip_path)
      error_message = "먼저 dr-failover/db/tools/build.py를 실행해 dist/db-failover.zip을 생성하세요."
    }
    precondition {
      condition = (
        try(tomap(local.build.source_sha256), tomap({})) == tomap({ for name in local.source_files : name => filesha256("${path.module}/src/${name}") }) &&
        try(local.build.zip_sha256, "") == try(filesha256(local.zip_path), "NOT_BUILT")
      )
      error_message = "소스·빌드 ZIP이 일치하지 않습니다. tools/build.py로 다시 빌드하세요."
    }
    precondition {
      condition     = data.aws_region.current.region == "us-east-1"
      error_message = "DB DR 자동화는 서울 장애와 분리된 버지니아 provider로 연결해야 합니다."
    }
  }

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy.execution_extra]
}

resource "aws_iam_role" "workflow" {
  name = "petclinic-db-failover-workflow-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnEquals    = { "aws:SourceArn" = local.workflow_arn }
      }
    }]
  })
}

resource "aws_iam_role_policy" "workflow" {
  name = "invoke-db-failover-only"
  role = aws_iam_role.workflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.db.arn
    }]
  })
}

resource "aws_sfn_state_machine" "db" {
  name       = local.workflow_name
  role_arn   = aws_iam_role.workflow.arn
  type       = "STANDARD"
  definition = templatefile("${path.module}/workflow.json.tftpl", { lambda_arn = aws_lambda_function.db.arn })
  depends_on = [aws_iam_role_policy.workflow]
}
