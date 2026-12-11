terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}
variable "activation_arn" { type = string }
variable "db_arn" { type = string }
variable "azure_role_arn" { type = string }
variable "azure_role_name" { type = string }
variable "azure_tenant_id" { type = string }
variable "azure_client_id" { type = string }
variable "zone_id" { type = string }
variable "domain" { type = string }
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
locals {
  name       = "petclinic-dr-orchestration"
  arn        = "arn:aws:states:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:stateMachine:${local.name}"
  executions = replace(local.arn, ":stateMachine:", ":execution:")
  zip        = "${path.module}/dist/orchestration.zip"
  manifest   = try(jsondecode(file("${path.module}/dist/manifest.json")), {})
  environment = {
    DOMAIN             = var.domain
    ZONE_ID            = var.zone_id
    STATE_MACHINE_ARN  = local.arn
    ACTIVATION_ARN     = var.activation_arn
    DB_ARN             = var.db_arn
    AZURE_TENANT_ID    = var.azure_tenant_id
    AZURE_CLIENT_ID    = var.azure_client_id
    AZURE_SUBSCRIPTION = "b560586a-65a7-4ad6-9301-a7ae749b0155"
    AZURE_RG           = "FINAL"
    AZURE_VM           = "Pet-DR-vm"
    AZURE_GATEWAY      = "Pet-DR-appgw"
  }
  handlers           = { start = "orchestrator.starter", worker = "orchestrator.handler", approval = "approval.handler", azure = "orchestrator.gateway_check" }
  execution_patterns = ["${local.executions}:*", "${replace(var.activation_arn, ":stateMachine:", ":execution:")}:*", "${replace(var.db_arn, ":stateMachine:", ":execution:")}:*"]
}
resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.handlers
  name              = "/aws/lambda/${local.name}-${each.key}"
  retention_in_days = 30
}
resource "aws_iam_role" "lambda" {
  for_each           = toset(["start", "worker", "approval"])
  name               = "${local.name}-${each.key}"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role_policy" "lambda" {
  for_each = aws_iam_role.lambda
  role     = each.value.id
  policy = jsonencode({ Version = "2012-10-17", Statement = concat([
    { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.lambda[each.key].arn}:*" }
    ], each.key == "start" ? [
    { Effect = "Allow", Action = ["states:ListExecutions", "states:StartExecution"], Resource = local.arn }
    ] : each.key == "approval" ? [
    { Effect = "Allow", Action = ["states:DescribeExecution", "states:GetExecutionHistory"], Resource = "${local.executions}:*" },
    { Effect = "Allow", Action = "states:SendTaskSuccess", Resource = "*", Condition = { StringEquals = { "aws:RequestedRegion" = data.aws_region.current.region } } }
    ] : [
    { Effect = "Allow", Action = "states:DescribeExecution", Resource = local.execution_patterns },
    { Effect = "Allow", Action = ["route53:GetHostedZone", "route53:ListResourceRecordSets"], Resource = "arn:aws:route53:::hostedzone/${var.zone_id}" },
    { Effect = "Allow", Action = "route53:GetChange", Resource = "arn:aws:route53:::change/*" },
    # [변경] : 운영 도메인의 A·AAAA DELETE/CREATE만 허용한다. 다른 도메인·레코드는 변경하지 못한다.
    { Effect = "Allow", Action = "route53:ChangeResourceRecordSets", Resource = "arn:aws:route53:::hostedzone/${var.zone_id}", Condition = { "ForAllValues:StringEquals" = {
      "route53:ChangeResourceRecordSetsNormalizedRecordNames" = [lower(trimsuffix(var.domain, "."))],
      "route53:ChangeResourceRecordSetsRecordTypes"           = ["A", "AAAA"],
      "route53:ChangeResourceRecordSetsActions"               = ["DELETE", "CREATE"]
    } } }
  ]) })
}
# [변경] : Entra 연합 subject를 보존하기 위해 Azure 조회 함수만 기존 역할을 재사용한다. DNS 권한은 별도 역할이다.
resource "aws_iam_role_policy" "azure_logs" {
  role   = var.azure_role_name
  name   = "dr-orchestration-azure-logs"
  policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.lambda["azure"].arn}:*" }] })
}
resource "aws_lambda_function" "function" {
  for_each         = local.handlers
  function_name    = "${local.name}-${each.key}"
  role             = each.key == "azure" ? var.azure_role_arn : aws_iam_role.lambda[each.key].arn
  filename         = local.zip
  source_code_hash = try(filebase64sha256(local.zip), null)
  runtime          = "python3.12"
  handler          = each.value
  timeout          = 90
  memory_size      = 256
  # [변경] : 시작 콘솔 중복 클릭을 직렬화하고 진행 중인 상위 실행이 있으면 거부한다.
  reserved_concurrent_executions = each.key == "start" ? 1 : -1
  environment { variables = merge(local.environment, { WORKER_ARN = "arn:aws:lambda:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:function:${local.name}-worker" }) }
  lifecycle {
    precondition {
      condition     = try(local.manifest.sources, {}) == { for name in fileset("${path.module}/src", "*.py") : name => filesha256("${path.module}/src/${name}") } && try(local.manifest.zip, "") == try(filesha256(local.zip), "NOT_BUILT") && try(local.manifest.team_zip, "") == filesha256("${path.module}/../dr-activation/dist/dr-failover-start.zip")
      error_message = "dr-orchestration/tools/build.py로 최신 소스·팀원 ZIP을 빌드하세요."
    }
  }
  depends_on = [aws_iam_role_policy.lambda, aws_iam_role_policy.azure_logs]
}
resource "aws_iam_role" "workflow" {
  name               = "${local.name}-workflow"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "states.amazonaws.com" }, Action = "sts:AssumeRole", Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }, ArnEquals = { "aws:SourceArn" = local.arn } } }] })
}
resource "aws_iam_role_policy" "workflow" {
  role = aws_iam_role.workflow.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = "lambda:InvokeFunction", Resource = [for f in aws_lambda_function.function : f.arn] },
    { Effect = "Allow", Action = "states:StartExecution", Resource = var.activation_arn }
  ] })
}
resource "aws_sfn_state_machine" "workflow" {
  name     = local.name
  type     = "STANDARD"
  role_arn = aws_iam_role.workflow.arn
  definition = templatefile("${path.module}/workflow.json.tftpl", {
    worker_arn     = aws_lambda_function.function["worker"].arn
    azure_arn      = aws_lambda_function.function["azure"].arn
    activation_arn = var.activation_arn
  })
  depends_on = [aws_iam_role_policy.workflow]
}
output "console_functions" { value = { for name, f in aws_lambda_function.function : name => f.function_name } }
output "state_machine_arn" { value = aws_sfn_state_machine.workflow.arn }
