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




if __name__ == '__main__':
    unittest.main()
