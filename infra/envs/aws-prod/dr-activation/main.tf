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

variable "db_failover_state_machine_arn" {
  type        = string
  default     = null
  description = "Gateway 준비 성공 후 자동 시작할 DB DR 상태 머신. null이면 앞단만 수행한다."
}

variable "db_source_workload_user" {
  type = string
  # [변경] : 관리자 계정 차단을 방지하고 실제 WAS 전용 계정만 사용한다.
  default     = "petclinic_app"
  description = "현재 EKS의 WAS가 사용하는 AWS DB 계정. 복제 계정과는 별개다."
  validation {
    condition     = var.db_source_workload_user == "petclinic_app"
    error_message = "DB 차단 대상은 전용 계정 petclinic_app만 허용합니다."
  }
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
    Statement = concat([{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.activate.arn
      }], var.db_failover_state_machine_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = "states:StartExecution"
      Resource = var.db_failover_state_machine_arn
    }])
  })
}

resource "aws_sfn_state_machine" "activate" {
  name     = local.workflow_name
  role_arn = aws_iam_role.workflow.arn
  type     = "STANDARD"
  definition = jsonencode({
    StartAt        = "StartVM"
    TimeoutSeconds = 1800
    States = merge({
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
          { Variable = "$.gateway.response.result", StringEquals = "ready", Next = var.db_failover_state_machine_arn == null ? "Done" : "StartDatabase" },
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
      }, var.db_failover_state_machine_arn == null ? {} : {
      StartDatabase = {
        Type     = "Task"
        Resource = "arn:aws:states:::states:startExecution"
        Parameters = {
          StateMachineArn = var.db_failover_state_machine_arn
          "Name.$"        = "States.Format('{}-db', $.vm.incident_id)"
          Input = {
            "incident.$"                                   = "$.vm.incident_id"
            mode                                           = "prepare"
            source_workload_user                           = var.db_source_workload_user
            "AWS_STEP_FUNCTIONS_STARTED_BY_EXECUTION_ID.$" = "$$.Execution.Id"
          }
        }
        ResultPath = "$.database"
        Next       = "Done"
      }
    })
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
