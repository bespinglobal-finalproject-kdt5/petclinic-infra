# 승인 함수는 DB·Azure·SG 권한 없이 이 상태 머신의 대기 실행만 재개한다.
resource "aws_cloudwatch_log_group" "approval" {
  name              = "/aws/lambda/${local.function_name}-approval"
  retention_in_days = var.log_retention_days
  tags              = { project = "petclinic", component = "db-dr" }
}

resource "aws_iam_role" "approval" {
  name = "${local.function_name}-approval-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "approval" {
  name = "review-and-resume-db-dr-only"
  role = aws_iam_role.approval.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["states:DescribeExecution", "states:GetExecutionHistory"]
        Resource = "arn:aws:states:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:execution:${local.workflow_name}:*"
      },
      {
        # SendTaskSuccess는 리소스별 권한 범위를 지원하지 않는다. 토큰은 이 실행의 이력에서만 읽는다.
        Effect   = "Allow"
        Action   = "states:SendTaskSuccess"
        Resource = "*"
        Condition = {
          StringEquals = { "aws:RequestedRegion" = data.aws_region.current.region }
        }
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.approval.arn}:log-stream:*"
      }
    ]
  })
}

resource "aws_lambda_function" "approval" {
  function_name    = "${local.function_name}-approval"
  role             = aws_iam_role.approval.arn
  filename         = local.zip_path
  source_code_hash = aws_lambda_function.db.source_code_hash
  handler          = "approval.handler"
  runtime          = "python3.12"
  timeout          = 60
  memory_size      = 256

  environment {
    variables = {
      STATE_MACHINE_ARN     = local.workflow_arn
      WORKFLOW_FUNCTION_ARN = aws_lambda_function.db.arn
    }
  }

  depends_on = [aws_iam_role_policy.approval]
}
