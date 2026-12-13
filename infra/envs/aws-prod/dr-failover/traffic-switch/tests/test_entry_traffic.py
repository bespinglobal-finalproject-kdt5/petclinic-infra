"""같은 Lambda에서 DNS 변경안을 조회·승인하고 이전 실행 문맥을 복원하는지 검증한다."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import MagicMock, patch

ENTRY = Path(__file__).resolve().parents[2] / 'azure-preparation/activation_entry.py'
WORKFLOW = 'arn:aws:states:us-east-1:123:stateMachine:dr'
ARN = WORKFLOW.replace(':stateMachine:', ':execution:') + ':DR-test'
FUNCTION = 'arn:aws:lambda:us-east-1:123:function:start'


class EntryTrafficTests(unittest.TestCase):
    def setUp(self):
        self.env = patch.dict(os.environ, {'ACTIVATION_STATE_MACHINE_ARN': WORKFLOW, 'AWS_LAMBDA_FUNCTION_NAME': 'start', 'DB_FUNCTION_ARN': 'arn:aws:lambda:us-east-1:123:function:db'})
        self.env.start()
        self.addCleanup(self.env.stop)
        boto = types.ModuleType('boto3')
        self.states = MagicMock()
        boto.client = MagicMock(return_value=self.states)
        config = types.ModuleType('botocore.config')
        config.Config = MagicMock()
        original = types.ModuleType('lambda_function')
        original.handler = MagicMock()
        backup = types.ModuleType('route53_backup')
        backup.backup_dns = MagicMock()
        with patch.dict(sys.modules, {'boto3': boto, 'botocore': types.ModuleType('botocore'), 'botocore.config': config, 'lambda_function': original, 'route53_backup': backup}):
            spec = importlib.util.spec_from_file_location('entry_test', ENTRY)
            self.module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(self.module)
        self.context = types.SimpleNamespace(invoked_function_arn=FUNCTION)
        self.initial = {'incident_id': 'DR-test', 'dns_backup': {'before': ['A', 'AAAA']}}
        self.states.describe_execution.return_value = {'status': 'RUNNING', 'stateMachineArn': WORKFLOW, 'input': json.dumps(self.initial)}
        self.review = {'incident_id': 'DR-test', 'dns': {'sha256': 'current-plan', 'change_batch': {'Changes': []}}, 'service': {'ready': True}, 'db': {'ready': True}}
        payload = {'action': 'await_dns', 'execution_arn': ARN, 'incident_id': 'DR-test', 'task_token': 'PRIVATE-CALLBACK-TOKEN'}
        self.states.get_paginator.return_value.paginate.return_value = [{'events': [
            {'id': 11, 'type': 'TaskScheduled', 'previousEventId': 10, 'taskScheduledEventDetails': {'resourceType': 'lambda', 'resource': 'invoke.waitForTaskToken', 'parameters': json.dumps({'FunctionName': FUNCTION, 'Payload': payload})}},
            {'id': 10, 'type': 'TaskStateEntered', 'stateEnteredEventDetails': {'name': 'Route53TrafficApproval', 'input': json.dumps(self.review)}}]}]

    def event(self, decision='ok', **changes):
        return dict({'action': 'Route53TrafficApproval', 'execution_arn': ARN, 'decision': decision,
                     'plan_sha256': 'current-plan'}, **changes)

    def test_inspect_returns_current_dns_service_and_db_without_token(self):
        result = self.module.handler(self.event('inspect'), self.context)
        self.assertEqual(result['dns'], self.review['dns'])
        self.assertIn('service', result)
        self.assertNotIn('PRIVATE-CALLBACK-TOKEN', json.dumps(result))
        self.states.send_task_success.assert_not_called()
        self.states.send_task_failure.assert_not_called()

    def test_ok_binds_current_plan_without_manual_write_confirmation(self):
        self.module.handler(self.event(), self.context)
        self.states.send_task_success.assert_called_once()
        proof = json.loads(self.states.send_task_success.call_args.kwargs['output'])
        self.assertEqual(proof['stage'], 'dns')
        self.assertEqual(proof['plan_sha256'], 'current-plan')
        self.assertNotIn('manual_write_confirmed', proof)

    def test_old_or_missing_plan_cannot_resume(self):
        for changes in ({'plan_sha256': 'old'}, {'plan_sha256': None}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.module.handler(self.event(**changes), self.context)
        self.states.send_task_success.assert_not_called()

    def test_no_is_a_failure_without_requiring_plan_or_write_confirmation(self):
        self.module.handler(self.event('no', plan_sha256=None), self.context)
        self.states.send_task_failure.assert_called_once()
        self.states.send_task_success.assert_not_called()

    def test_unified_front_and_db_approvals_use_current_task_only(self):
        # 독립 승인 함수 삭제 후에도 같은 시작 Lambda가 모든 승인 단계를 처리해야 한다.
        for state, (action, wait, stage) in self.module.APPROVAL_STAGES.items():
            with self.subTest(stage=stage):
                db_stage = stage in ('fence', 'comparison', 'app_start')
                review = ({'incident': 'DR-test', stage: {}} if db_stage else
                          (self.review if stage == 'dns' else
                           ({'incident_id': 'DR-test', 'dns_backup': {}} if stage == 'dns_backup' else
                            {'vm': {'incident_id': 'DR-test'}, 'gateway': {'response': {}}})))
                payload = {('mode' if db_stage else 'action'): wait,
                           ('incident' if db_stage else 'incident_id'): 'DR-test',
                           'execution_arn': ARN, 'task_token': 'PRIVATE-CALLBACK-TOKEN'}
                function = os.environ['DB_FUNCTION_ARN'] if db_stage else FUNCTION
                self.states.get_paginator.return_value.paginate.return_value = [{'events': [
                    {'id': 11, 'type': 'TaskScheduled', 'previousEventId': 10,
                     'taskScheduledEventDetails': {'resourceType': 'lambda', 'resource': 'invoke.waitForTaskToken',
                     'parameters': json.dumps({'FunctionName': function, 'Payload': payload})}},
                    {'id': 10, 'type': 'TaskStateEntered', 'stateEnteredEventDetails': {'name': state, 'input': json.dumps(review)}}]}]
                for decision in ('inspect', 'ok', 'no'):
                    ok_count = self.states.send_task_success.call_count
                    no_count = self.states.send_task_failure.call_count
                    result = self.module.handler(dict(self.event(decision), action=action), self.context)
                    self.assertEqual(self.states.send_task_success.call_count - ok_count, decision == 'ok')
                    self.assertEqual(self.states.send_task_failure.call_count - no_count, decision == 'no')
                    self.assertNotIn('PRIVATE-CALLBACK-TOKEN', json.dumps(result))
                wrong = next(value[0] for value in self.module.APPROVAL_STAGES.values() if value[0] != action)
                with self.assertRaises(ValueError):
                    self.module.handler(dict(self.event(), action=wrong), self.context)

    def test_already_processed_dns_approval_cannot_be_reused(self):
        pages = self.states.get_paginator.return_value.paginate.return_value
        pages[0]['events'].insert(0, {'id': 12, 'type': 'TaskSucceeded'})
        with self.assertRaises(ValueError):
            self.module.handler(self.event(), self.context)
        self.states.send_task_success.assert_not_called()

    def traffic_event(self):
        return {'action': 'traffic_context', 'execution_arn': ARN, 'db_result': {
            'status': 'done', 'request': {'incident': 'DR-test', 'mode': 'start_app'},
            'evidence': {'remote': {'incident': 'DR-test', 'mode': 'start_app', 'was_ready': True,
                'web_ready': True, 'api_read_tested': True, 'subscription_disabled': True,
                'sequence_corrected': True, 'workers': 0, 'db_handoff_id': 'handoff'}}}}

    def gateway_history(self, incident='DR-test'):
        self.states.get_paginator.return_value.paginate.return_value = [{'events': [{
            'stateEnteredEventDetails': {'name': 'GatewayApproval', 'input': json.dumps({
                'vm': {'incident_id': incident}, 'gateway': {'response': {'result': 'ready',
                'configuration_matches': True, 'gateway_public_ip': '4.230.17.213'}}})}}]}]

    def test_context_restores_original_backup_approved_ip_and_completed_handoff(self):
        self.gateway_history()
        result = self.module.handler(self.traffic_event(), self.context)
        self.assertEqual(result['backup'], self.initial['dns_backup'])
        self.assertEqual(result['expected_ip'], '4.230.17.213')
        self.assertEqual(result['db']['handoff_id'], 'handoff')
        self.assertFalse(result['db']['api_write_tested'])

    def test_incomplete_app_result_cannot_start_traffic_checks(self):
        event = self.traffic_event()
        event['db_result']['evidence']['remote']['api_read_tested'] = False
        with self.assertRaises(ValueError):
            self.module.handler(event, self.context)

    def test_other_incident_gateway_record_is_rejected(self):
        self.gateway_history('DR-other')
        with self.assertRaises(ValueError):
            self.module.handler(self.traffic_event(), self.context)


if __name__ == '__main__':
    unittest.main()
