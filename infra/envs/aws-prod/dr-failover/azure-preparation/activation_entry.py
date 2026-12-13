# Lambda petclinic-dr-failover-start가 실행할 Python 코드 파일
"""기존 Lambda 한 개에서 DNS 백업·전체 시작·팀원 작업을 구분한다."""
import json
import os
import re
import time

import boto3
from botocore.config import Config
from lambda_function import handler as original_handler
# [변경]: 별도 DNS 폴더의 백업 코드를 같은 Lambda ZIP에 포함해 호출한다.
from route53_backup import backup_dns

states = boto3.client('stepfunctions', config=Config(
    connect_timeout=3, read_timeout=5,
    retries={'mode': 'standard', 'total_max_attempts': 2}))


# [변경]: 단계별 이벤트와 대기 태스크를 연결해 DNS 승인을 VM·Gateway 승인에 재사용하지 못하게 한다.
APPROVAL_STAGES = {
    'Route53BackupApproval': ('Route53BackupApproval', 'await_backup', 'dns_backup'),
    'VmApproval': ('VmApproval', 'await_vm', 'vm'),
    'GatewayApproval': ('GatewayApproval', 'await_gateway', 'gateway'),
    'Route53TrafficApproval': ('Route53TrafficApproval', 'await_dns', 'dns'),
    # [변경]: 같은 실행 ARN과 진입 Lambda에서 기존 DB callback도 단계별로 승인한다.
    'AwsAzureDataApproval': ('AwsAzureDataApproval', 'await_comparison', 'comparison'),
    'AwsDbBlockApproval': ('AwsDbBlockApproval', 'await_fence', 'fence'),
    'AzureAppStartApproval': ('AzureAppStartApproval', 'await_app_start', 'app_start'),
}


def approve_stage(event, context):
    # [변경] : 현재 실행의 승인 대기 토큰만 이력에서 찾아 같은 실행을 재개한다.
    arn = event.get('execution_arn')
    prefix = os.environ['ACTIVATION_STATE_MACHINE_ARN'].replace(':stateMachine:', ':execution:') + ':'
    if not isinstance(arn, str) or not arn.startswith(prefix) or not re.fullmatch(r'[A-Za-z0-9_-]{1,80}', arn[len(prefix):]):
        raise ValueError('통합 DR 상태 머신의 실행 ARN을 입력하세요')
    decision = event.get('decision')
    if decision not in ('inspect', 'ok', 'no'):
        raise ValueError('decision은 inspect, ok, no 중 하나여야 합니다')
    execution = states.describe_execution(executionArn=arn)
    if execution.get('status') != 'RUNNING' or execution.get('stateMachineArn') != os.environ['ACTIVATION_STATE_MACHINE_ARN']:
        raise ValueError('현재 진행 중인 앞단 실행만 승인할 수 있습니다')
    events = []
    for page in states.get_paginator('get_execution_history').paginate(
            executionArn=arn, reverseOrder=True, includeExecutionData=True):
        events.extend(page['events'])
        if any(e['type'].endswith('StateEntered') for e in page['events']):
            break
    ordered = sorted(events, key=lambda e: e['id'], reverse=True)
    entered = next((e for e in ordered if e['type'].endswith('StateEntered')), None)
    if not entered or entered['stateEnteredEventDetails']['name'] not in APPROVAL_STAGES:
        raise ValueError('현재 DR 승인 대기 단계가 아닙니다')
    check_action, wait_action, stage = APPROVAL_STAGES[entered['stateEnteredEventDetails']['name']]
    if event.get('action') != check_action:
        raise ValueError('현재 대기 단계에 맞는 확인 이벤트를 사용하세요')
    review = json.loads(entered['stateEnteredEventDetails']['input'])
    db_stage = stage in ('fence', 'comparison', 'app_start')
    if db_stage:
        incident, summary = review['incident'], review[stage]
    elif stage == 'dns':
        incident, summary = review['incident_id'], {'dns': review['dns'], 'service': review['service'], 'db': review['db']}
    else:
        incident = review['incident_id'] if stage == 'dns_backup' else review['vm']['incident_id']
        summary = review['dns_backup'] if stage == 'dns_backup' else (review['gateway']['response'] if stage == 'gateway' else review['vm'])
    scheduled = next((e for e in ordered if e['type'] == 'TaskScheduled' and e.get('previousEventId') == entered['id']), None)
    if not scheduled or any(e['id'] > scheduled['id'] and e['type'] in (
            'TaskSucceeded', 'TaskFailed', 'TaskTimedOut', 'TaskStateExited', 'TaskStateAborted',
            'TaskStartFailed', 'TaskSubmitFailed', 'ExecutionAborted') for e in ordered):
        raise ValueError('승인 요청이 준비되지 않았거나 이미 처리됐습니다')
    details = scheduled['taskScheduledEventDetails']
    params = json.loads(details['parameters'])
    payload = params.get('Payload', {})
    if isinstance(payload, str):
        payload = json.loads(payload)
    # [변경]: DB 대기 태스크는 기존 DB Lambda가 받으므로 해당 ARN·mode·incident를 별도로 검증한다.
    function_arn = (os.environ['DB_FUNCTION_ARN'] if db_stage else
                    context.invoked_function_arn.split(':function:')[0] + ':function:' + os.environ['AWS_LAMBDA_FUNCTION_NAME'])
    if (details.get('resourceType') != 'lambda'
            or details.get('resource') not in ('invoke', 'invoke.waitForTaskToken')
            or params.get('FunctionName') != function_arn
            or payload.get('mode' if db_stage else 'action') != wait_action
            or payload.get('execution_arn') != arn
            or payload.get('incident' if db_stage else 'incident_id') != incident
            or not isinstance(payload.get('task_token'), str) or not payload['task_token']):
        raise ValueError('현재 실행의 승인 토큰 연결을 확인할 수 없습니다')
    if decision == 'inspect' and stage == 'dns':
        return {'status': 'waiting_for_approval', 'execution_arn': arn, 'incident_id': incident,
                'stage': stage, 'dns': review['dns'], 'service': review['service'], 'db': review['db']}
    if decision == 'inspect':
        return {'status': 'waiting_for_approval', 'execution_arn': arn,
                'incident_id': incident, 'stage': stage, stage: summary}
    if stage == 'dns' and decision == 'ok' and event.get('plan_sha256') != review['dns']['sha256']:
        raise ValueError('현재 콘솔에 표시된 DNS 변경안의 plan_sha256을 입력하세요')
    # [변경]: no는 성공 응답의 분기값이 아니라 실패 신호로 보내 승인 Task 자체를 중단한다.
    if decision == 'no':
        states.send_task_failure(taskToken=payload['task_token'], error='ManualApprovalDenied',
                                 cause=json.dumps({'incident_id': incident, 'stage': stage, 'decision': 'no'}))
    else:
        states.send_task_success(taskToken=payload['task_token'], output=json.dumps({'approved': True, 'stage': stage, 'incident': incident,
                                                    'plan_sha256': review['dns']['sha256'] if stage == 'dns' else None}))
    return {'status': 'resume_requested' if decision == 'ok' else 'rejection_sent', 'execution_arn': arn}


def traffic_context(event):
    # [변경]: 중간 DB 작업에서 출력 형태가 바뀌어도 최초 DNS 백업과 승인했던 Gateway IP를 같은 실행 이력에서 복원한다.
    arn = event['execution_arn']
    prefix = os.environ['ACTIVATION_STATE_MACHINE_ARN'].replace(':stateMachine:', ':execution:') + ':'
    if not isinstance(arn, str) or not arn.startswith(prefix):
        raise ValueError('현재 통합 실행 ARN이 필요합니다')
    execution = states.describe_execution(executionArn=arn)
    if execution.get('status') != 'RUNNING' or execution.get('stateMachineArn') != os.environ['ACTIVATION_STATE_MACHINE_ARN']:
        raise ValueError('현재 통합 실행이 아닙니다')
    initial = json.loads(execution['input'])
    result = event['db_result']
    remote = result['evidence']['remote']
    incident = initial['incident_id']
    if (result.get('status') != 'done' or result['request'].get('mode') != 'start_app'
            or result['request'].get('incident') != incident or remote.get('incident') != incident
            or remote.get('mode') != 'start_app' or remote.get('workers') != 0
            or not all(remote.get(key) is True for key in
                       ('was_ready', 'web_ready', 'api_read_tested', 'subscription_disabled', 'sequence_corrected'))
            or not remote.get('db_handoff_id')):
        raise ValueError('DB·앱 전환 완료 결과가 일치하지 않습니다')
    gateway = None
    for page in states.get_paginator('get_execution_history').paginate(
            executionArn=arn, reverseOrder=True, includeExecutionData=True):
        for record in page['events']:
            details = record.get('stateEnteredEventDetails', {})
            if details.get('name') == 'GatewayApproval':
                data = json.loads(details['input'])
                if data['vm'].get('incident_id') != incident:
                    raise ValueError('Gateway 확인 사고번호 불일치')
                gateway = data['gateway']['response']
                break
        if gateway is not None:
            break
    if not gateway or gateway.get('result') != 'ready' or gateway.get('configuration_matches') is not True:
        raise ValueError('같은 실행의 Gateway 승인 자료가 없습니다')
    return {'incident_id': incident, 'backup': initial['dns_backup'],
            'expected_ip': gateway['gateway_public_ip'], 'health_deadline': int(time.time()) + 900,
            'db': {'ready': True, 'handoff_id': remote['db_handoff_id'], 'api_write_tested': False}}


def handler(event, context):
    if not isinstance(event, dict):
        raise ValueError('JSON 객체 이벤트가 필요합니다')
    action = event.get('action')
    if action in {config[0] for config in APPROVAL_STAGES.values()}:
        return approve_stage(event, context)
    if action == 'traffic_context':
        return traffic_context(event)
    if action in ('traffic_service_check', 'traffic_plan_dns', 'traffic_change_dns', 'traffic_poll_dns', 'traffic_external_check'):
        from traffic_switch import handler as traffic_handler
        return traffic_handler(event, context)
    if action in ('await_backup', 'await_vm', 'await_gateway', 'await_dns'):
        # [변경] : callback 태스크는 토큰을 반환·기록하지 않고 사람의 승인 신호를 기다린다.
        return {'status': 'waiting_for_approval'}
    if action == 'dr_start':
        # [변경] : 선언 확인 없이 백업·인프라 기동을 진행하지 않는다.
        if event.get('dr_declared') is not True:
            raise ValueError('DR 선언·승인 후 dr_declared=true로 제출하세요')
        # [변경] : 기존 작업 함수를 직접 순서대로 실행하지 않고 기존 상태 머신에 전체 진행을 맡긴다.
        incident = event.get('incident_id')
        if incident is None:
            incident = 'DR-' + context.aws_request_id.replace('-', '')[:28]
        if not isinstance(incident, str) or not re.fullmatch(r'[A-Za-z0-9-]{1,40}', incident):
            raise ValueError('incident_id는 영문·숫자·하이픈 1~40자만 허용합니다')
        workflow = os.environ['ACTIVATION_STATE_MACHINE_ARN']
        for arn in (workflow, os.environ.get('DB_STATE_MACHINE_ARN')):
            if not arn:
                continue
            running = states.get_paginator('list_executions').paginate(
                stateMachineArn=arn, statusFilter='RUNNING')
            if next(iter(running.search('executions[]')), None):
                raise ValueError('진행 중인 앞단 또는 DB DR이 있습니다. 기존 실행을 확인하세요')
        # [변경] : 백업 예외는 그대로 전파해 상태 머신 시작을 막는다.
        backup = backup_dns({'action': 'backup', 'dr_declared': True}, context)
        response = states.start_execution(stateMachineArn=workflow, name=incident + '-front',
                                          input=json.dumps({'incident_id': incident, 'dns_backup': backup}))
        return {'incident_id': incident, 'execution_arn': response['executionArn'],
                'dns_backup': backup}
    if action in ('start_vm', 'ensure_gateway', 'validate'):
        # [변경] : 기존 Step Functions 입력과 팀원 구현은 그대로 사용한다.
        return original_handler(event, context)
    raise ValueError('지원 action: dr_start, Route53BackupApproval, VmApproval, GatewayApproval, AwsDbBlockApproval, AwsAzureDataApproval, AzureAppStartApproval, Route53TrafficApproval, start_vm, ensure_gateway, validate')
