terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

variable "azure_tenant_id" {
  type = string
}

variable "azure_client_id" {
  type = string
}

data "aws_caller_identity" "current" {}

locals {
  function_name = "petclinic-dr-failover-start"
  workflow_name = "petclinic-dr-azure-activation"
  zip_path      = "${path.module}/dist/dr-failover-start.zip"
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.function_name}"
  retention_in_days = 30
}

resource "aws_iam_role" "lambda" {
  name = "${local.function_name}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "lambda" {
  name = "issue-entra-oidc-token-and-write-logs"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.lambda.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = "sts:GetWebIdentityToken"
        Resource = "*"
        Condition = {
          "ForAllValues:StringEquals" = {
            "sts:IdentityTokenAudience" = "api://AzureADTokenExchange"
          }
          Null = {
            "sts:IdentityTokenAudience" = "false"
          }
          StringEquals = {
            "sts:SubjectMode" = "AWSIdentity"
          }
          NumericLessThanEquals = {
            "sts:DurationSeconds" = 300
          }
        }
      }
    ]
  })
}

resource "aws_lambda_function" "activate" {
  function_name    = local.function_name
  role             = aws_iam_role.lambda.arn
  filename         = local.zip_path
  source_code_hash = filebase64sha256(local.zip_path)
  handler          = "lambda_function.handler"
  runtime          = "python3.12"
  memory_size      = 256
  timeout          = 30

  environment {
    variables = {
      AZURE_TENANT_ID    = var.azure_tenant_id
      AZURE_CLIENT_ID    = var.azure_client_id
      AZURE_SUBSCRIPTION = "b560586a-65a7-4ad6-9301-a7ae749b0155"
      AZURE_RG           = "FINAL"
      AZURE_VM           = "Pet-DR-vm"
      AZURE_GATEWAY      = "Pet-DR-appgw"
    }
  }

  depends_on = [aws_iam_role_policy.lambda]
}

resource "aws_iam_role" "workflow" {
  name = "${local.workflow_name}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnEquals = {
          "aws:SourceArn" = "arn:aws:states:us-east-1:${data.aws_caller_identity.current.account_id}:stateMachine:${local.workflow_name}"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "workflow" {
  name = "invoke-activation-lambda"
  role = aws_iam_role.workflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.activate.arn
    }]
  })
}

resource "aws_sfn_state_machine" "activate" {
  name     = local.workflow_name
  role_arn = aws_iam_role.workflow.arn
  type     = "STANDARD"
  definition = jsonencode({
    StartAt        = "StartVM"
    TimeoutSeconds = 1800
    States = {
      StartVM = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload      = { action = "start_vm", "context.$" = "$" }
        }
        OutputPath = "$.Payload"
        Next       = "VMResult"
      }
      VMResult = {
        Type = "Choice"
        Choices = [
          { Variable = "$.result", StringEquals = "ready", Next = "PrepareGateway" },
          { Variable = "$.result", StringEquals = "pending", Next = "WaitVM" }
        ]
        Default = "UnexpectedResult"
      }
      WaitVM = {
        Type        = "Wait"
        SecondsPath = "$.wait_seconds"
        Next        = "StartVM"
      }
      PrepareGateway = {
        Type       = "Pass"
        Parameters = { "vm.$" = "$" }
        Next       = "EnsureGateway"
      }
      EnsureGateway = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload      = { action = "ensure_gateway", "context.$" = "$" }
        }
        ResultSelector = { "response.$" = "$.Payload" }
        ResultPath     = "$.gateway"
        Next           = "GatewayResult"
      }
      GatewayResult = {
        Type = "Choice"
        Choices = [
          { Variable = "$.gateway.response.result", StringEquals = "ready", Next = "Done" },
          { Variable = "$.gateway.response.result", StringEquals = "pending", Next = "WaitGateway" }
        ]
        Default = "UnexpectedResult"
      }
      WaitGateway = {
        Type        = "Wait"
        SecondsPath = "$.gateway.response.wait_seconds"
        Next        = "EnsureGateway"
      }
      Done             = { Type = "Succeed" }
      UnexpectedResult = { Type = "Fail", Error = "UnexpectedAzureResult" }
    }
  })

  depends_on = [aws_iam_role_policy.workflow]
}

output "state_machine_arn" {
  value = aws_sfn_state_machine.activate.arn
}

# DB 전용 Lambda가 같은 Entra 연합 subject를 사용하도록 역할 참조만 공개한다.
output "execution_role_arn" {
  value = aws_iam_role.lambda.arn
}

output "execution_role_name" {
  value = aws_iam_role.lambda.name
}
