"""콘솔 비교 요약과 같은 실행 callback 승인·거절·중복 방지를 검증한다."""
import contextlib
import copy
import io
import json
import os
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import Mock, patch

from test_manual_flow import INCIDENT, ROOT, load, worker, lambda_module, snapshot

MACHINE = 'arn:aws:states:us-east-1:723926525504:stateMachine:petclinic-db-failover'
EXECUTION = MACHINE.replace(':stateMachine:', ':execution:') + ':test-prepare'
FUNCTION = 'arn:aws:lambda:us-east-1:723926525504:function:petclinic-db-failover'
TOKEN = 'private-callback-token'


def approval_module():
    client = Mock()
    for name in ('TaskDoesNotExist', 'TaskTimedOut', 'InvalidToken'):
        setattr(client.exceptions, name, type(name, (Exception,), {}))
    with patch.dict(sys.modules, {'boto3': types.SimpleNamespace(client=Mock(return_value=client)),
            'botocore': types.ModuleType('botocore'), 'botocore.config': types.SimpleNamespace(Config=Mock())}), \
            patch.dict(os.environ, {'STATE_MACHINE_ARN': MACHINE, 'WORKFLOW_FUNCTION_ARN': FUNCTION}):
        return load('approval_test', ROOT / 'src/approval.py')


def execution_and_events():
    execution = {'executionArn': EXECUTION, 'stateMachineArn': MACHINE, 'status': 'RUNNING',
                 'input': json.dumps({'mode': 'prepare', 'incident': INCIDENT})}
    payload = {'mode': 'await_comparison', 'incident': INCIDENT, 'execution_arn': EXECUTION, 'task_token': TOKEN}
    events = [
        {'id': 101, 'type': 'TaskStateEntered', 'stateEnteredEventDetails': {
            'name': 'WaitForManualComparison', 'input': json.dumps({'incident': INCIDENT,
            'comparison': {'status': 'MATCH', 'tables': []}})}},
        {'id': 102, 'type': 'TaskScheduled', 'previousEventId': 101, 'taskScheduledEventDetails': {
            'resourceType': 'lambda', 'resource': 'invoke.waitForTaskToken',
            'parameters': json.dumps({'FunctionName': FUNCTION, 'Payload': payload})}},
        {'id': 103, 'type': 'TaskSubmitted'}]
    return execution, events


class ComparisonSummary(unittest.TestCase):
    def setUp(self):
        self.w = worker()
        self.tables = {name: {'count': 3, 'sha256': 'same-' + name} for name in self.w.probe['TABLES']}

    def test_summary_only_exposes_counts_matches_and_mismatch_list(self):
        result = self.w.comparison_summary({'tables': self.tables, 'status': 'OBSERVED'},
                                           {'tables': copy.deepcopy(self.tables)})
        self.assertEqual(result['status'], 'MATCH')
        self.assertEqual(len(result['tables']), 9)
        self.assertTrue(all(row['match'] for row in result['tables']))
        self.assertEqual(set(result), {'status', 'tables', 'different_tables'})
        self.assertTrue(all(set(row) == {'table', 'aws_count', 'azure_count', 'match'} for row in result['tables']))
        self.assertNotIn('sha256', json.dumps(result))
        self.assertEqual(result['tables'][0]['aws_count'], 3)
        self.assertNotIn('password', json.dumps(result))

    def test_equal_count_changed_hash_is_shown_as_different(self):
        azure = copy.deepcopy(self.tables)
        azure['owners']['sha256'] = 'different'
        result = self.w.comparison_summary({'tables': self.tables}, {'tables': azure})
        self.assertEqual(result['status'], 'MISMATCH')
        self.assertEqual(result['different_tables'], ['owners'])
        self.assertFalse(result['tables'][0]['match'])

    def test_missing_source_or_table_is_unknown_not_a_match(self):
        for tables in ({}, {k: v for k, v in self.tables.items() if k != 'owners'}):
            with self.subTest(tables=tables):
                result = self.w.comparison_summary({'tables': tables}, {'tables': self.tables})
                self.assertEqual(result['status'], 'UNCONFIRMED')
                self.assertIsNone(result['tables'][0]['match'])

    def test_prepare_output_preserves_both_snapshots_for_console_review(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            self.w.ROOT = Path(folder)
            (self.w.ROOT / (INCIDENT + '-claim')).write_text('{}')
            self.w.CONFIG = {'incident': INCIDENT, 'mode': 'prepare', 'network': {'removed': 2}}
            before = snapshot()
            before['tables'] = self.tables
            self.w.command = Mock(return_value='')
            self.w.secret = Mock(return_value='not-printed')
            self.w.inspect = Mock(return_value=before)
            self.w.fence_account = Mock(return_value={'status': 'ACCOUNT_FENCED', 'role': 'petclinic_app'})
            self.w.source_snapshot = Mock(return_value={'status': 'OBSERVED', 'tables': self.tables})
            self.w.sql = Mock(return_value={})
            with contextlib.redirect_stdout(io.StringIO()) as stdout:
                self.w.main()
            result = json.loads(stdout.getvalue())
            self.assertEqual(result['source']['tables'], self.tables)
            self.assertEqual(result['azure']['tables'], self.tables)
            self.assertEqual(result['comparison']['status'], 'MATCH')


class CallbackWorkflow(unittest.TestCase):
    def test_prepare_cannot_finish_or_cutover_without_callback(self):
        flow = json.loads((ROOT / 'workflow.json.tftpl').read_text().replace('${lambda_arn}', FUNCTION))
        states = flow['States']
        self.assertEqual(flow['StartAt'], 'ValidateStart')
        self.assertEqual(states['ValidateStart']['Choices'][0]['And'][1]['StringEquals'], 'prepare')
        self.assertEqual(states['ValidateStart']['Default'], 'InvalidStart')
        self.assertEqual(states['Result']['Choices'][1]['Next'], 'ReviewComparison')
        self.assertEqual(states['ReviewComparison']['Next'], 'WaitForManualComparison')
        self.assertNotIn('prepare.$', states['ReviewComparison']['Parameters'])
        self.assertEqual(states['ReviewComparison']['Parameters']['aws_write_fence.$'], '$.evidence.remote.account_fence')
        waiting = states['WaitForManualComparison']
        self.assertTrue(waiting['Resource'].endswith('.waitForTaskToken'))
        self.assertEqual(waiting['Parameters']['Payload']['task_token.$'], '$$.Task.Token')
        self.assertNotIn('TimeoutSeconds', flow)
        self.assertNotIn('TimeoutSeconds', waiting)
        self.assertEqual(waiting['Next'], 'ComparisonDecision')
        self.assertEqual(states['ComparisonDecision']['Default'], 'ComparisonRejected')
        self.assertEqual(states['ComparisonDecision']['Choices'][0]['Next'], 'BuildPreflightRequest')
        self.assertEqual(states['ReviewPreflight']['Next'], 'WaitForPreflightApproval')
        self.assertEqual(states['WaitForPreflightApproval']['Next'], 'PreflightDecision')
        self.assertEqual(states['PreflightDecision']['Choices'][0]['Next'], 'BuildCutoverRequest')
        self.assertTrue(states['BuildCutoverRequest']['Parameters']['preflight_confirmed'])
        self.assertTrue(states['BuildCutoverRequest']['Parameters']['manual_comparison_confirmed'])
        self.assertEqual(states['BuildCutoverRequest']['Next'], 'RunDbStep')
        self.assertEqual(states['Result']['Choices'][0]['Next'], 'ReviewAppStart')
        # 존재하지 않는 상태로 이동하는 경로도 검사한다.
        for state in states.values():
            for key in ('Next', 'Default'):
                if key in state:
                    self.assertIn(state[key], states)
            for choice in state.get('Choices', []):
                self.assertIn(choice['Next'], states)

    def test_registration_never_calls_azure_or_leaks_token(self):
        module = lambda_module()
        module.remote_job = Mock()
        result = module.handler({'mode': 'await_comparison', 'incident': INCIDENT,
                                 'execution_arn': EXECUTION, 'task_token': TOKEN}, None)
        self.assertEqual(result['status'], 'waiting_for_manual_comparison')
        self.assertNotIn(TOKEN, json.dumps(result))
        module.remote_job.assert_not_called()


class ApprovalHandler(unittest.TestCase):
    def setUp(self):
        self.m = approval_module()
        self.execution, self.events = execution_and_events()
        self.m.states.describe_execution.return_value = self.execution
        self.m.states.get_paginator.return_value.paginate.return_value = [
            {'events': sorted(self.events, key=lambda e: e['id'], reverse=True)}]

    def test_approve_resumes_same_execution_without_starting_a_new_one(self):
        result = self.m.handler({'execution_arn': EXECUTION, 'decision': 'approve'},
                                types.SimpleNamespace(aws_request_id='approval-request'))
        call = self.m.states.send_task_success.call_args.kwargs
        self.assertEqual(call['taskToken'], TOKEN)
        self.assertTrue(json.loads(call['output'])['approved'])
        self.assertEqual(result['execution_arn'], EXECUTION)
        self.assertEqual(result['status'], 'resume_requested')
        self.assertNotIn(TOKEN, json.dumps(result))
        self.m.states.start_execution.assert_not_called()

    def test_inspect_returns_summary_without_resuming(self):
        result = self.m.handler({'execution_arn': EXECUTION, 'decision': 'inspect'}, None)
        self.assertEqual(result['comparison']['status'], 'MATCH')
        self.m.states.send_task_success.assert_not_called()
        self.assertNotIn(TOKEN, json.dumps(result))

    def test_reject_returns_false_and_does_not_rollback(self):
        result = self.m.handler({'execution_arn': EXECUTION, 'decision': 'reject'}, None)
        self.assertFalse(json.loads(self.m.states.send_task_success.call_args.kwargs['output'])['approved'])
        self.assertEqual(result['status'], 'rejection_sent')

    def test_other_account_machine_or_implicit_decision_is_rejected_before_aws(self):
        for event in ({'execution_arn': EXECUTION.replace('723926525504', '000000000000'), 'decision': 'approve'},
                      {'execution_arn': EXECUTION.replace('petclinic-db-failover', 'other'), 'decision': 'approve'},
                      {'execution_arn': EXECUTION}, {'execution_arn': EXECUTION, 'decision': True}):
            with self.subTest(event=event), self.assertRaises(ValueError):
                self.m.handler(event, None)
        self.m.states.describe_execution.assert_not_called()

    def test_completed_or_different_active_state_is_rejected(self):
        cases = []
        for status in ('SUCCEEDED', 'FAILED', 'ABORTED', 'TIMED_OUT'):
            cases.append((dict(self.execution, status=status), self.events))
        events = copy.deepcopy(self.events)
        events.append({'id': 110, 'type': 'TaskStateEntered', 'stateEnteredEventDetails': {'name': 'RunDbStep'}})
        cases.append((self.execution, events))
        events = copy.deepcopy(self.events)
        events.append({'id': 104, 'type': 'TaskSucceeded'})
        cases.append((self.execution, events))
        for execution, events in cases:
            with self.subTest(execution=execution, events=events), self.assertRaises(ValueError):
                self.m.pending_comparison(execution, events)

    def test_token_bound_to_another_execution_or_incident_is_rejected(self):
        for changes in ({'execution_arn': EXECUTION + '-other'}, {'incident': 'OTHER'}, {'mode': 'cutover'}):
            events = copy.deepcopy(self.events)
            details = events[1]['taskScheduledEventDetails']
            parameters = json.loads(details['parameters'])
            parameters['Payload'].update(changes)
            details['parameters'] = json.dumps(parameters)
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.m.pending_comparison(self.execution, events)

    def test_pagination_reads_current_wait_state_not_a_stale_token(self):
        latest = sorted(self.events, key=lambda e: e['id'], reverse=True)
        self.m.states.get_paginator.return_value.paginate.return_value = [
            {'events': latest[:1]}, {'events': latest[1:]}]
        result = self.m.handler({'execution_arn': EXECUTION, 'decision': 'approve'}, None)
        self.assertEqual(result['status'], 'resume_requested')
        self.m.states.get_paginator.return_value.paginate.assert_called_once_with(
            executionArn=EXECUTION, reverseOrder=True, includeExecutionData=True,
            PaginationConfig={'PageSize': 100})

    def test_duplicate_callback_is_not_retried_as_a_new_execution(self):
        self.m.states.send_task_success.side_effect = self.m.states.exceptions.TaskDoesNotExist()
        with self.assertRaisesRegex(ValueError, '이미 처리'):
            self.m.handler({'execution_arn': EXECUTION, 'decision': 'approve'}, None)
        self.m.states.start_execution.assert_not_called()


if __name__ == '__main__':
    unittest.main()
