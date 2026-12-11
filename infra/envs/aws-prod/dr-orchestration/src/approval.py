"""상위 실행의 DNS 변경 배치를 콘솔에서 확인·승인한다. DB 승인은 기존 함수를 사용한다."""
import json
import os
import re
import boto3
from botocore.config import Config

states = boto3.client('stepfunctions', config=Config(connect_timeout=4, read_timeout=10,
    retries={'mode': 'standard', 'total_max_attempts': 2}))


def handler(event, context):
    arn = event.get('execution_arn', '')
    prefix = os.environ['STATE_MACHINE_ARN'].replace(':stateMachine:', ':execution:') + ':'
    if not arn.startswith(prefix) or not re.fullmatch(r'[A-Za-z0-9_-]{1,80}', arn[len(prefix):]):
        raise ValueError('상위 DR 실행 ARN이 필요합니다')
    execution = states.describe_execution(executionArn=arn)
    if execution['status'] != 'RUNNING':
        raise ValueError('실행 중인 작업만 승인할 수 있습니다')
    events = []
    for page in states.get_paginator('get_execution_history').paginate(executionArn=arn,
            reverseOrder=True, includeExecutionData=True):
        events.extend(page['events'])
        if any(e['type'].endswith('StateEntered') for e in page['events']):
            break
    entered = next(e for e in events if e['type'].endswith('StateEntered'))
    if entered['stateEnteredEventDetails']['name'] != 'WaitForDNSApproval':
        raise ValueError('현재 DNS 승인 대기가 아닙니다')
    data = json.loads(entered['stateEnteredEventDetails']['input'])
    scheduled = next((e for e in events if e['type'] == 'TaskScheduled'
                      and e['previousEventId'] == entered['id']), None)
    if not scheduled or any(e['id'] > scheduled['id'] and e['type'] in
            ('TaskSucceeded', 'TaskFailed', 'TaskTimedOut', 'TaskStateExited', 'TaskStateAborted') for e in events):
        raise ValueError('대기 준비 전이거나 이미 종료된 요청입니다')
    params = json.loads(scheduled['taskScheduledEventDetails']['parameters'])
    payload = params['Payload']
    if (params['FunctionName'] != os.environ['WORKER_ARN'] or payload['action'] != 'await_dns'
            or payload['execution_arn'] != arn):
        raise ValueError('승인 토큰의 실행 연결 불일치')
    decision = event.get('decision')
    if decision == 'inspect':
        return {'dns': data['dns'], 'service': data['service'], 'db': data['db']}
    if decision not in ('approve', 'reject') or event.get('stage') != 'dns':
        raise ValueError('decision: approve/reject와 stage: dns가 필요합니다')
    if decision == 'approve' and (event.get('manual_write_confirmed') is not True
            or event.get('plan_sha256') != data['dns']['sha256']):
        raise ValueError('화면 등록 확인과 현재 DNS 배치 sha256을 입력하세요')
    # [변경] : callback 토큰은 응답·로그로 노출하지 않고 현재 실행만 재개한다.
    states.send_task_success(taskToken=payload['task_token'], output=json.dumps({
        'approved': decision == 'approve', 'stage': 'dns',
        'manual_write_confirmed': event.get('manual_write_confirmed') is True,
        'plan_sha256': event.get('plan_sha256'), 'request_id': context.aws_request_id}))
    return {'status': 'decision_sent', 'execution_arn': arn}
