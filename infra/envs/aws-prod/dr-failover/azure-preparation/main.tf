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
  description = "동시 실행 확인용 기존 DB 상태 머신. 통합 그래프에서는 새 자식 실행을 시작하지 않는다."
}

# [변경]: DB Lambda를 합쳐 배포하지 않고 기존 처리 코드와 실행 정의만 연결한다.
variable "db_function_arn" {
  type    = string
  default = null
}
variable "db_workflow_definition" {
  type    = string
  default = null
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
  workflow_name = "petclinic-dr-failover-start"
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

# [변경] : 선언·DNS 백업을 거친 뒤 기존 VM·Gateway 코드를 호출하도록 진입점과 패키지만 연결한다.
resource "aws_lambda_function" "activate" {
  function_name    = local.function_name
  role             = aws_iam_role.lambda.arn
  filename         = terraform_data.activation_entry.output.zip_path
  source_code_hash = try(filebase64sha256(local.activation_entry_zip), null)
  handler          = "activation_entry.handler"
  runtime          = "python3.12"
  memory_size      = 256
  # [변경]: Backend health·HTTPS·API 조회를 같은 Lambda에서 처리할 실행 시간을 확보한다.
  timeout = 180

  # 노드 교체 동안 운영의 DR 시작 Lambda ZIP을 유지한다.
  lifecycle {
    ignore_changes = [source_code_hash]
  }

  environment {
    variables = {
      AZURE_TENANT_ID              = var.azure_tenant_id
      AZURE_CLIENT_ID              = var.azure_client_id
      AZURE_SUBSCRIPTION           = "b560586a-65a7-4ad6-9301-a7ae749b0155"
      AZURE_RG                     = "FINAL"
      AZURE_VM                     = "Pet-DR-vm"
      AZURE_GATEWAY                = "Pet-DR-appgw"
      DOMAIN                       = var.dns_backup_domain
      HOSTED_ZONE_ID               = data.aws_route53_zone.dns_backup.zone_id
      ACTIVATION_STATE_MACHINE_ARN = local.activation_entry_workflow
      DB_STATE_MACHINE_ARN         = var.db_failover_state_machine_arn == null ? "" : var.db_failover_state_machine_arn
      DB_FUNCTION_ARN              = var.db_function_arn == null ? "" : var.db_function_arn
    }
  }
  depends_on = [aws_iam_role_policy.lambda]
}

resource "aws_iam_role" "workflow" {
  # [변경] : 상태 머신 표시 이름과 역할 이름을 분리해 기존 Lambda 역할과의 이름 충돌·역할 교체를 피한다.
  name = "petclinic-dr-azure-activation-role"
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
      }], var.db_function_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = var.db_function_arn
    }])
  })
}

resource "aws_sfn_state_machine" "activate" {
  name     = local.workflow_name
  role_arn = aws_iam_role.workflow.arn
  type     = "STANDARD"
  definition = jsonencode({
    StartAt        = "Route53BackupResult"
    TimeoutSeconds = 610200
    States = merge({
      # [변경] : 백업 원본을 콘솔에 표시하고 승인 전에는 기존 인프라 작업을 시작하지 않는다.
      Route53BackupResult = {
        Type = "Pass"
        Next = "Route53BackupApproval"
      }
      Route53BackupApproval = {
        Type           = "Task"
        Resource       = "arn:aws:states:::lambda:invoke.waitForTaskToken"
        TimeoutSeconds = 86400
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload = {
            action            = "await_backup"
            "incident_id.$"   = "$.incident_id"
            "execution_arn.$" = "$$.Execution.Id"
            "task_token.$"    = "$$.Task.Token"
          }
        }
        ResultPath = "$.backup_approval"
        # [변경]: ok는 성공 신호로 다음 단계로 이동하고 no는 Task 실패로 종료하므로 승인 Choice를 두지 않는다.
        Next = "StartVM"
      }
      # [변경] : 중지·할당 해제된 VM을 시작하고 Running까지 폴링한다. 평상시 VM 중지는 여기서 수행하지 않는다.
      StartVM = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload      = { action = "start_vm", "context.$" = "$" }
        }
        OutputPath = "$.Payload"
        Next       = "VmReadyCheck"
      }
      VmReadyCheck = {
        Type = "Choice"
        Choices = [
          { Variable = "$.result", StringEquals = "ready", Next = "VmResult" },
          { Variable = "$.result", StringEquals = "pending", Next = "WaitVM" }
        ]
        Default = "UnexpectedResult"
      }
      WaitVM = {
        Type        = "Wait"
        SecondsPath = "$.wait_seconds"
        Next        = "StartVM"
      }
      # [변경] : 팀원 ZIP의 ensure_gateway를 호출한다. Gateway가 없으면 생성하고, 있으면 구성·준비 상태를 검증한다.
      EnsureGateway = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload      = { action = "ensure_gateway", "context.$" = "$" }
        }
        ResultSelector = { "response.$" = "$.Payload" }
        ResultPath     = "$.gateway"
        Next           = "GatewayReadyCheck"
      }
      GatewayReadyCheck = {
        Type = "Choice"
        Choices = [
          { Variable = "$.gateway.response.result", StringEquals = "ready", Next = "GatewayResult" },
          { Variable = "$.gateway.response.result", StringEquals = "pending", Next = "WaitGateway" }
        ]
        Default = "UnexpectedResult"
      }
      WaitGateway = {
        # [변경]: Gateway 준비 재조회는 Azure 응답의 간격 대신 요청한 5분 간격으로 고정한다.
        Type    = "Wait"
        Seconds = 300
        Next    = "EnsureGateway"
      }
      # [변경]: VM Running·사설 IP 결과를 사람이 확인한 뒤에만 다음 작업을 허용한다.
      VmResult = {
        Type = "Pass"
        # [변경]: 별도 PrepareGateway 노드 없이 팀원 Gateway 함수가 요구하는 vm 입력을 결과 표시 단계에서 준비한다.
        Parameters = { "vm.$" = "$" }
        Next       = "VmApproval"
      }
      VmApproval = {
        Type           = "Task"
        Resource       = "arn:aws:states:::lambda:invoke.waitForTaskToken"
        TimeoutSeconds = 86400
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload = {
            action            = "await_vm"
            "incident_id.$"   = "$.vm.incident_id"
            "execution_arn.$" = "$$.Execution.Id"
            "task_token.$"    = "$$.Task.Token"
          }
        }
        ResultPath = "$.vm_approval"
        # [변경]: ok는 성공 신호로 다음 단계로 이동하고 no는 Task 실패로 종료하므로 승인 Choice를 두지 않는다.
        Next = "EnsureGateway"
      }
      # [변경]: Gateway 구성·공인 IP 결과를 사람이 확인한 뒤에만 다음 작업을 허용한다.
      GatewayResult = {
        Type = "Pass"
        Next = "GatewayApproval"
      }
      GatewayApproval = {
        Type           = "Task"
        Resource       = "arn:aws:states:::lambda:invoke.waitForTaskToken"
        TimeoutSeconds = 86400
        Parameters = {
          FunctionName = aws_lambda_function.activate.arn
          Payload = {
            action            = "await_gateway"
            "incident_id.$"   = "$.vm.incident_id"
            "execution_arn.$" = "$$.Execution.Id"
            "task_token.$"    = "$$.Task.Token"
          }
        }
        # [변경]: Gateway 승인 결과의 사고번호로 DB 계정 차단 입력을 바로 만들어 별도 준비·시작 검사 노드를 제거한다.
        ResultSelector = {
          "incident.$"         = "$.incident"
          mode                 = "fence"
          source_workload_user = var.db_source_workload_user
        }
        ResultPath = var.db_function_arn == null ? "$.gateway_approval" : "$"
        # [변경]: ok는 성공 신호로 다음 단계로 이동하고 no는 Task 실패로 종료하므로 승인 Choice를 두지 않는다.
        Next = var.db_function_arn == null ? "Done" : "AwsDbAccount"
      }
      Done             = { Type = "Succeed" }
      UnexpectedResult = { Type = "Fail", Error = "UnexpectedAzureResult" }
      }, local.db_inline_states, local.db_early_phase_states, local.traffic_states, jsondecode(var.db_function_arn == null ? "{}" : jsonencode({
        # [변경]: petclinic_app DB 계정 차단 상태를 먼저 확인·승인받고 데이터 비교로 진행한다.
        AwsDbBlockResult = {
          Type = "Pass"
          Parameters = {
            "incident.$" = "$.request.incident"
            "fence.$"    = "$.evidence.remote.account_fence"
          }
          Next = "AwsDbBlockApproval"
        }
        AwsDbBlockApproval = {
          Type           = "Task"
          Resource       = "arn:aws:states:::lambda:invoke.waitForTaskToken"
          TimeoutSeconds = 86400
          Parameters = {
            FunctionName = var.db_function_arn
            Payload = {
              mode              = "await_fence"
              "incident.$"      = "$.incident"
              "execution_arn.$" = "$$.Execution.Id"
              "task_token.$"    = "$$.Task.Token"
            }
          }
          ResultSelector = {
            "incident.$"         = "$.incident"
            mode                 = "prepare"
            source_workload_user = var.db_source_workload_user
            aws_fence_confirmed  = true
          }
          ResultPath = "$"
          Next       = "AwsAzureDataDiff"
        }
    })))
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

# [변경]: 백업 대상 도메인을 환경 입력으로 두어 운영 도메인 변경 시 같은 흐름을 재사용한다.
variable "dns_backup_domain" {
  type        = string
  default     = "mission-critical.site"
  description = "백업 대상 운영 도메인. Hosted Zone ID는 실제 공개 존 조회 결과에서 읽는다."
}
# [변경]: 공개 존 ID를 실제 조회해 잘못된 존이나 고정 ID로 백업하지 않도록 한다.
data "aws_route53_zone" "dns_backup" {
  name         = var.dns_backup_domain
  private_zone = false
}
# [변경]: 팀원 원본 ZIP을 보존하면서 통합 패키지와 소스 검증 정보를 한곳에서 참조한다.
locals {
  activation_entry_zip = "${path.module}/dist/activation-entry.zip"
  activation_entry_sources = {
    "activation_entry.py" = "${path.module}/activation_entry.py"
    "route53_backup.py"   = "${path.module}/../route53-backup/route53_backup.py"
    "traffic_switch.py"   = "${path.module}/../traffic-switch/traffic_switch.py"
  }
  activation_entry_manifest = try(jsondecode(file("${path.module}/dist/activation-entry-manifest.json")), {})
  activation_entry_workflow = "arn:aws:states:us-east-1:${data.aws_caller_identity.current.account_id}:stateMachine:${local.workflow_name}"
}
# [변경]: 새 Lambda 없이 기존 함수에서 DNS 백업·기존 실행 승인에 필요한 권한만 추가한다.
resource "aws_iam_role_policy" "activation_entry" {
  name = "dns-backup-and-start-existing-workflow"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["route53:GetHostedZone", "route53:ListResourceRecordSets"], Resource = data.aws_route53_zone.dns_backup.arn },
      { Effect = "Allow", Action = "states:StartExecution", Resource = local.activation_entry_workflow },
      { Effect = "Allow", Action = ["states:DescribeExecution", "states:GetExecutionHistory"], Resource = "${replace(local.activation_entry_workflow, ":stateMachine:", ":execution:")}:*" },
      # [변경]: callback API는 리소스 수준 권한을 지원하지 않아 현재 대기 토큰으로만 승인한다.
      { Effect = "Allow", Action = ["states:SendTaskSuccess", "states:SendTaskFailure"], Resource = "*" },
      { Effect = "Allow", Action = "states:ListExecutions", Resource = compact([local.activation_entry_workflow, var.db_failover_state_machine_arn]) }
    ]
  })
}

# [변경]: 최신 소스와 ZIP이 일치하고 추가 권한이 준비된 뒤 기존 Lambda 패키지를 연결한다.
resource "terraform_data" "activation_entry" {
  input = { zip_path = local.activation_entry_zip }
  lifecycle {
    precondition {
      condition = (
        try(local.activation_entry_manifest.source_sha256, {}) == { for name, source_path in local.activation_entry_sources : name => filesha256(source_path) } &&
        try(local.activation_entry_manifest.team_zip_sha256, "") == filesha256(local.zip_path) &&
        try(local.activation_entry_manifest.zip_sha256, "") == try(filesha256(local.activation_entry_zip), "NOT_BUILT")
      )
      error_message = "tools/build_activation_entry.py로 최신 진입 파일과 팀원 ZIP을 다시 빌드하세요."
    }
  }
  depends_on = [aws_iam_role_policy.activation_entry, aws_iam_role_policy.traffic_switch]
}

# [변경]: 원본 DB 템플릿을 재사용하되 계정 차단·비교는 각 단계의 실제 이름과 자체 재조회 경로를 갖는다.
locals {
  db_original_states = try(jsondecode(var.db_workflow_definition).States, {})
  db_approval_next = {
    WaitForManualComparison = "BuildCutoverRequest"
    WaitForAppStartApproval = "AppHandoff"
  }
  db_state_names = { for name in keys(local.db_original_states) : name => lookup({
    Done = var.db_function_arn == null ? "Done" : "Route53TrafficRequest"
    # [변경]: 실제 Azure DB 전환 요청·작업·완료 판단 이름을 운영자가 지정한 이름으로 맞춘다.
    BuildCutoverRequest     = "DrDbRequest"
    RunDbStep               = "AzureDbRun"
    Result                  = "AzureDbCheck"
    ReviewComparison        = "AwsAzureDataResult"
    ReviewAppStart          = "AzureAppResult"
    WaitForManualComparison = "AwsAzureDataApproval"
    WaitForAppStartApproval = "AzureAppStartApproval"
  }, name, "Db${name}") }
  db_inline_states = { for name, state in local.db_original_states : local.db_state_names[name] => merge(
    state,
    contains(keys(state), "Next") ? { Next = local.db_state_names[lookup(local.db_approval_next, name, state.Next)] } : {},
    contains(keys(state), "Default") ? { Default = local.db_state_names[state.Default] } : {},
    # [변경]: 계정 차단·비교 완료 판단은 각 전용 Check로 옮기고 이 공통 분기는 DB 전환·앱 기동에만 사용한다.
    contains(keys(state), "Choices") ? { Choices = [for choice in state.Choices : merge(choice, { Next = local.db_state_names[choice.Next] })
    if !contains(["prepare", "preflight"], try(choice.And[1].StringEquals, ""))] } : {},
    contains(keys(local.db_approval_next), name) ? { TimeoutSeconds = 86400 } : {},
    # [변경]: 별도 preflight 노드 없이 기존 cutover 작업 내부에서 차단·복제 상태를 검사한다.
    name == "BuildCutoverRequest" ? { Parameters = {
      "incident.$"                = "$.incident"
      mode                        = "cutover"
      manual_comparison_confirmed = true
      automatic_preflight         = true
    } } : {}
  ) if !contains(["BuildPreflightRequest", "ReviewPreflight", "WaitForPreflightApproval", "ValidateStart", "InvalidStart", "Done", "ComparisonDecision", "ComparisonRejected", "PreflightDecision", "PreflightRejected", "AppStartDecision", "AppStartRejected"], name) }

  db_early_phases = {
    AwsDbAccount     = { mode = "fence", check = "AwsDbBlockCheck", result = "AwsDbBlockResult", wait = "AwsDbBlockWait", restore = "AwsDbBlockRestoreRequest" }
    AwsAzureDataDiff = { mode = "prepare", check = "AwsAzureDataCheck", result = "AwsAzureDataResult", wait = "AwsAzureDataWait", restore = "AwsAzureDataRestoreRequest" }
  }
  # [변경]: Lambda·SQL은 복제하지 않고 기존 작업 호출 정의를 재사용해 콘솔에서 단계별 작업 이름을 구분한다.
  db_early_phase_states = merge([for task, phase in local.db_early_phases : {
    (task) = merge(try(local.db_original_states.RunDbStep, {}), { Next = phase.check })
    (phase.check) = {
      Type = "Choice"
      Choices = [
        { And = [{ Variable = "$.status", StringEquals = "done" }, { Variable = "$.request.mode", StringEquals = phase.mode }], Next = phase.result },
        { And = [{ Variable = "$.status", StringEquals = "pending" }, { Variable = "$.request.mode", StringEquals = phase.mode }], Next = phase.wait }
      ]
      Default = "DbBlocked"
    }
    # [변경]: 계정 차단·데이터 비교 결과의 재조회 간격을 30초로 통일한다.
    (phase.wait)    = { Type = "Wait", Seconds = 30, Next = phase.restore }
    (phase.restore) = { Type = "Pass", OutputPath = "$.request", Next = task }
  } if var.db_function_arn != null]...)
}

# [변경]: DB·앱 완료 이후 기존 검증·DNS 전환 기능을 같은 실행에 연결하며 별도 상태 머신을 만들지 않는다.
locals {
  traffic_definition = jsondecode(templatefile("${path.module}/../traffic-switch/workflow.json.tftpl", { lambda_arn = aws_lambda_function.activate.arn }))
  traffic_states     = { for name, state in local.traffic_definition.States : name => state if var.db_function_arn != null }
}

# [변경]: 이전 orchestration의 DNS 권한을 재사용하되 현재 운영 존·도메인의 A/AAAA 전환만 허용한다.
resource "aws_iam_role_policy" "traffic_switch" {
  name = "approved-route53-traffic-switch"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "route53:GetChange", Resource = "arn:aws:route53:::change/*" },
      {
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = data.aws_route53_zone.dns_backup.arn
        Condition = {
          "ForAllValues:StringEquals" = {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = [lower(trimsuffix(var.dns_backup_domain, "."))]
            "route53:ChangeResourceRecordSetsRecordTypes"           = ["A", "AAAA"]
            "route53:ChangeResourceRecordSetsActions"               = ["DELETE", "CREATE"]
          }
          Null = {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = "false"
            "route53:ChangeResourceRecordSetsRecordTypes"           = "false"
            "route53:ChangeResourceRecordSetsActions"               = "false"
          }
        }
      }
    ]
  })
}
