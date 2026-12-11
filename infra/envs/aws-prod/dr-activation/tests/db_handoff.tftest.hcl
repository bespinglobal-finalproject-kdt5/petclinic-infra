# 모의 AWS provider로 앞단 성공/실패 경로·사고번호 전달·권한 범위를 검증한다.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "723926525504" }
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
  db_source_workload_user       = "petclinic_app"
}

run "gateway_success_starts_db_with_same_incident" {
  command = apply

  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayResult.Choices[0].Next == "StartDatabase"
    error_message = "Gateway 준비 성공 후에만 DB 시작 단계로 이동해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Resource == "arn:aws:states:::states:startExecution"
    error_message = "수동 비교 대기를 앞단 30분 제한에 묶지 않도록 DB는 비동기로 시작한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters.StateMachineArn == var.db_failover_state_machine_arn
    error_message = "실제 DB 모듈 ARN을 호출해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters.Input["incident.$"] == "$.vm.incident_id"
    error_message = "VM 단계가 보존한 incident_id를 DB incident로 그대로 전달해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters.Input.mode == "prepare" && jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters.Input.source_workload_user == "petclinic_app"
    error_message = "담당자가 DB 입력을 다시 만들지 않고 현재 업무 계정으로 prepare를 시작해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters["Name.$"] == "States.Format('{}-db', $.vm.incident_id)"
    error_message = "중복 시작을 피하도록 같은 사고번호는 같은 DB 실행 이름을 사용해야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Parameters.Input["AWS_STEP_FUNCTIONS_STARTED_BY_EXECUTION_ID.$"] == "$$.Execution.Id"
    error_message = "콘솔에서 앞단과 DB 실행의 연관 관계를 확인할 수 있어야 한다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.ResultPath == "$.database" && jsondecode(aws_sfn_state_machine.activate.definition).States.StartDatabase.Next == "Done"
    error_message = "앞단 결과에 자식 실행 ARN을 보존하고 시작 접수 후 종료해야 한다."
  }
}

run "not_ready_or_failure_never_reaches_db" {
  command = apply

  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.VMResult.Default == "UnexpectedResult" && jsondecode(aws_sfn_state_machine.activate.definition).States.VMResult.Choices[1].Next == "WaitVM"
    error_message = "VM 미준비·실패 경로는 DB 시작으로 이어지면 안 된다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayResult.Default == "UnexpectedResult" && jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayResult.Choices[1].Next == "WaitGateway"
    error_message = "Gateway 미준비·실패 경로는 DB 시작으로 이어지면 안 된다."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.UnexpectedResult.Type == "Fail"
    error_message = "예상하지 않은 앞단 결과는 실패 종료해야 한다."
  }
  assert {
    condition     = jsondecode(aws_iam_role_policy.workflow.policy).Statement[1].Action == "states:StartExecution" && jsondecode(aws_iam_role_policy.workflow.policy).Statement[1].Resource == var.db_failover_state_machine_arn
    error_message = "앞단 실행 역할의 추가 권한은 해당 DB 상태 머신 시작에만 한정한다."
  }
}

run "disabled_db_preserves_activation_only" {
  command = apply
  variables {
    db_failover_state_machine_arn = null
  }

  assert {
    condition     = jsondecode(aws_sfn_state_machine.activate.definition).States.GatewayResult.Choices[0].Next == "Done" && !contains(keys(jsondecode(aws_sfn_state_machine.activate.definition).States), "StartDatabase")
    error_message = "DB 모듈을 끄면 기존 앞단 전용 동작을 보존해야 한다."
  }
  assert {
    condition     = length(jsondecode(aws_iam_role_policy.workflow.policy).Statement) == 1
    error_message = "DB 비활성화 상태에서는 DB 시작 권한도 추가하지 않는다."
  }
}
