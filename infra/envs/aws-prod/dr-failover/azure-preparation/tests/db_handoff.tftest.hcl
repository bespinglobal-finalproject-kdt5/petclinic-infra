# [변경]: 실서비스를 실행하지 않는 mock provider로 같은 그래프의 DB 연결·승인 경계를 검증한다.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "723926525504" }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "ZTEST", arn = "arn:aws:route53:::hostedzone/ZTEST" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:us-east-1:723926525504:function:petclinic-dr-failover-start" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::723926525504:role/mock-dr-role" }
  }
}
variables {
  azure_tenant_id               = "test-tenant"
  azure_client_id               = "test-client"
  db_failover_state_machine_arn = "arn:aws:states:us-east-1:723926525504:stateMachine:petclinic-db-failover"
  db_function_arn               = "arn:aws:lambda:us-east-1:723926525504:function:petclinic-db-failover"
  db_workflow_definition        = templatefile("../db/workflow.json.tftpl", { lambda_arn = "arn:aws:lambda:us-east-1:723926525504:function:petclinic-db-failover" })
}
run "unified_db_graph_and_approval_boundaries" {
  command = plan
  # [변경]: DB 자동 판단·결과 표시·승인 노드의 이름 규칙과 연결을 함께 검증한다.
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.AzureDbCheck.Type == "Choice" && jsondecode(aws_sfn_state_machine.activate.definition).States.AwsAzureDataResult.Next == "AwsAzureDataApproval" && jsondecode(aws_sfn_state_machine.activate.definition).States.AwsDbBlockResult.Next == "AwsDbBlockApproval" && jsondecode(aws_sfn_state_machine.activate.definition).States.AzureAppResult.Next == "AzureAppStartApproval"
    error_message = "DB 단계도 ReadyCheck·Result·Approval 이름과 연결 규칙을 따라야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayApproval.Next == "AwsDbAccount" && jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayApproval.ResultSelector.mode == "fence" && jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayApproval.ResultSelector["incident.$"] == "$.incident" && !contains(keys(jsondecode(aws_sfn_state_machine.activate.definition).States), "DbValidateStart")
    error_message = "Gateway 승인 Task에서 DB 계정 차단 입력을 만들고 기존 DB 작업으로 바로 연결해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.AzureDbRun.Parameters.FunctionName == var.db_function_arn
    error_message = "DB 작업은 기존 Lambda를 그대로 호출해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.AwsAzureDataApproval.Next == "DrDbRequest" && jsondecode(aws_sfn_state_machine.activate.definition).States.AwsDbBlockApproval.ResultSelector.aws_fence_confirmed == true && !contains(keys(jsondecode(aws_sfn_state_machine.activate.definition).States), "DbBuildPreflightRequest") && jsondecode(aws_sfn_state_machine.activate.definition).States.AzureAppStartApproval.Next == "DbAppHandoff"
    error_message = "각 DB 승인은 Task 하나로 다음 단계에 직접 연결해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.VmReadyCheck.Choices[1].Next == "WaitVM" && jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayReadyCheck.Choices[1].Next == "WaitGateway"
    error_message = "준비 중인 인프라는 자동 재조회해야 한다."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.workflow.policy).Statement[1].Action == "lambda:InvokeFunction" && jsondecode(aws_iam_role_policy.workflow.policy).Statement[1].Resource == var.db_function_arn
    error_message = "통합 역할의 추가 호출 권한은 해당 DB Lambda로 한정한다."
  }
}
run "disabled_db_preserves_activation_only" {
  command = plan
  variables {
    db_failover_state_machine_arn = null
    db_function_arn               = null
    db_workflow_definition        = null
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayApproval.Next == "Done" && !contains(keys(jsondecode(aws_sfn_state_machine.activate.definition).States), "StartDatabase")
    error_message = "DB가 비활성화되면 Gateway 승인 후 앞단 완료로 끝나야 한다."
  }
}
