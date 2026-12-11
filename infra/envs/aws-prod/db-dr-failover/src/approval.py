"""AWS 콘솔에서 같은 실행의 데이터 비교·전환 직전 상태를 단계별로 승인한다."""
import json
import os
import re

import boto3
from botocore.config import Config

states = boto3.client('stepfunctions', region_name='us-east-1', config=Config(
    connect_timeout=4, read_timeout=10, retries={'mode': 'standard', 'total_max_attempts': 2}))
STATE_MACHINE = os.environ['STATE_MACHINE_ARN']
WORKFLOW_FUNCTION = os.environ['WORKFLOW_FUNCTION_ARN']
# [변경] : 같은 승인 Lambda가 두 대기를 처리하되 서로의 승인 신호를 재사용하지 않는다.
WAIT_STATES = {'WaitForManualComparison': ('comparison', 'await_comparison'),
               'WaitForPreflightApproval': ('preflight', 'await_preflight'),
               'WaitForAppStartApproval': ('app_start', 'await_app_start')}


def pending_comparison(execution, events):
    if execution.get('stateMachineArn') != STATE_MACHINE or execution.get('status') != 'RUNNING':
        raise ValueError('이 DR 상태 머신에서 현재 실행 중인 작업만 승인할 수 있습니다')
    original = json.loads(execution['input'])
    incident = original.get('incident')
    if original.get('mode') != 'prepare' or not isinstance(incident, str) or not re.fullmatch(r'[A-Za-z0-9-]{1,40}', incident):
        raise ValueError('prepare 사고번호 불일치')
    ordered = sorted(events, key=lambda event: event['id'], reverse=True)
    entered = next((event for event in ordered if event['type'].endswith('StateEntered')), None)
    if not entered or entered.get('stateEnteredEventDetails', {}).get('name') not in WAIT_STATES:
        raise ValueError('현재 실행은 비교·전환 직전·앱 기동 승인 대기 상태가 아닙니다')
    stage, mode = WAIT_STATES[entered['stateEnteredEventDetails']['name']]
    review = json.loads(entered['stateEnteredEventDetails']['input'])
    if review.get('incident') != incident or not isinstance(review.get(stage), dict):
        raise ValueError('승인 요약·사고번호 불일치')
    scheduled = next((event for event in ordered if event['type'] == 'TaskScheduled'
                      and event.get('previousEventId') == entered['id']), None)
    if not scheduled:
        raise ValueError('승인 대기 작업이 아직 준비되지 않았습니다')
    if any(event['id'] > scheduled['id'] and event['type'] in (
            'TaskSucceeded', 'TaskFailed', 'TaskTimedOut', 'TaskStateExited', 'TaskStateAborted',
            'TaskStartFailed', 'TaskSubmitFailed', 'ExecutionAborted') for event in ordered):
        raise ValueError('이미 완료·실패·취소된 승인 요청입니다')
    details = scheduled['taskScheduledEventDetails']
    parameters = json.loads(details['parameters'])
    payload = parameters.get('Payload', {})
    if isinstance(payload, str):
        payload = json.loads(payload)
    if (details.get('resourceType') != 'lambda'
            or details.get('resource') not in ('invoke', 'invoke.waitForTaskToken')
            or parameters.get('FunctionName') != WORKFLOW_FUNCTION
            or payload.get('mode') != mode or payload.get('incident') != incident
            or payload.get('execution_arn') != execution.get('executionArn')
            or not isinstance(payload.get('task_token'), str) or not payload['task_token']):
        raise ValueError('현재 실행의 callback 토큰 연결을 확인할 수 없습니다')
    return incident, payload['task_token'], stage, review[stage]


def handler(event, context):
    execution_arn, decision = event.get('execution_arn'), event.get('decision')
    prefix = STATE_MACHINE.replace(':stateMachine:', ':execution:') + ':'
    if (not isinstance(execution_arn, str) or not execution_arn.startswith(prefix)
            or not re.fullmatch(r'[A-Za-z0-9_-]{1,80}', execution_arn[len(prefix):])):
        raise ValueError('이 DR 상태 머신의 실행 ARN을 입력하세요')
    if decision not in ('inspect', 'approve', 'reject'):
        raise ValueError('decision은 inspect, approve, reject 중 하나여야 합니다')
    execution = states.describe_execution(executionArn=execution_arn)
    events = []
    # 최신 대기 태스크까지 조회한다. 토큰을 응답·로그·새 저장소에 복사하지 않는다.
    for page in states.get_paginator('get_execution_history').paginate(
            executionArn=execution_arn, reverseOrder=True, includeExecutionData=True,
            PaginationConfig={'PageSize': 100}):
        events.extend(page['events'])
        if any(event['type'].endswith('StateEntered') for event in page['events']):
            break
    incident, token, stage, summary = pending_comparison(execution, events)
    if decision != 'inspect' and event.get('stage', 'comparison') != stage:
        raise ValueError('현재 승인 단계와 다릅니다. inspect로 확인하거나 stage를 명시하세요')
    if decision == 'inspect':
        return {'status': {'comparison': 'waiting_for_manual_comparison', 'preflight': 'waiting_for_preflight_approval', 'app_start': 'waiting_for_app_start_approval'}[stage],
                'incident': incident, 'execution_arn': execution_arn, 'stage': stage, stage: summary}
    # 실행 이력에서 현재 대기 토큰만 찾아 전달한다. 별도 cutover 실행은 만들지 않는다.
    try:
        states.send_task_success(taskToken=token, output=json.dumps({
            'approved': decision == 'approve', 'incident': incident, 'stage': stage,
            'decision_request_id': getattr(context, 'aws_request_id', None)}))
    except (states.exceptions.TaskDoesNotExist, states.exceptions.TaskTimedOut,
            states.exceptions.InvalidToken):
        raise ValueError('대기 신호가 이미 처리됐거나 만료·취소됐습니다. 실행 이력을 확인하세요') from None
    return {'status': 'resume_requested' if decision == 'approve' else 'rejection_sent',
            'incident': incident, 'execution_arn': execution_arn, 'stage': stage}
