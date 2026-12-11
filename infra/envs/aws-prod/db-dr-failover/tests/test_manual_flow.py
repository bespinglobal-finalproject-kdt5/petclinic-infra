"""클라우드·DB 호출 없이 수동 비교 신호와 전환 중단 조건을 검증한다."""
import copy
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
INCIDENT = 'DR-20261211-014406'


def load(name, file, **values):
    module = types.ModuleType(name)
    module.__file__ = str(file)
    module.__dict__.update(values)
    exec(compile(file.read_bytes(), str(file), 'exec'), module.__dict__)
    return module


def worker():
    return load('worker_test', ROOT / 'src/worker.py', PROBE=(ROOT / 'src/probe.py').read_bytes())


def lambda_module():
    errors = types.ModuleType('botocore.exceptions')
    for name in ('ClientError', 'EndpointConnectionError', 'ReadTimeoutError', 'ConnectTimeoutError'):
        setattr(errors, name, type(name, (Exception,), {}))
    modules = {'boto3': types.SimpleNamespace(client=Mock()),
               'botocore': types.ModuleType('botocore'),
               'botocore.config': types.SimpleNamespace(Config=Mock()), 'botocore.exceptions': errors}
    with patch.dict(sys.modules, modules), patch.dict(os.environ, {
            'RDS_SECURITY_GROUP_ID': 'sg-db', 'WRITER_SECURITY_GROUP_IDS': '["sg-eks","sg-proxy"]'}):
        return load('lambda_test', ROOT / 'src/lambda_function.py')


def snapshot():
    return {'subscription': {'subenabled': True, 'subpublications': ['petclinic_pub']},
            'relations': [{'schema': 'public', 'table': name, 'state': 'r'}
                          for name in worker().probe['TABLES']],
            'workers': 1, 'tables': {'owners': {'count': 21, 'sha256': 'corrected'}},
            'errors': {'apply_error_count': 2, 'sync_error_count': 0}}


class WorkerFlow(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.w = worker()
        self.w.ROOT = Path(self.temp.name)
        self.prepared = {'status': 'ok', 'incident': INCIDENT, 'mode': 'prepare', 'observed_at': 1,
                         'azure': {'tables': {'owners': 'old'}, 'errors': {}},
                         'source': {'workload_user': 'petclinic_app'}, 'network': {'removed': 2},
                         'tables_match': False, 'account_fence': {'status': 'ACCOUNT_FENCED', 'role': 'petclinic_app'}}
        self.prepare_path = self.w.ROOT / (INCIDENT + '-prepare')
        self.prepare_path.write_text(json.dumps({'output': self.prepared}))
        (self.w.ROOT / (INCIDENT + '-claim')).write_text('{}')
        (self.w.ROOT / 'active-incident').write_text(INCIDENT)
        (self.w.ROOT / (INCIDENT + '-preflight')).write_text(json.dumps({'output': {'status': 'ok', 'incident': INCIDENT, 'mode': 'preflight', 'preflight_id': 'preflight-test'}}))
        self.w.CONFIG = {'incident': INCIDENT, 'mode': 'cutover', 'manual_comparison_confirmed': True,
                         'network': {'status': 'EKS_PROXY_FENCE_VERIFIED'}, 'preflight_confirmed': True, 'preflight_id': 'preflight-test'}

    def test_old_mismatched_prepare_can_continue_after_manual_confirmation(self):
        self.assertEqual(self.w.confirmed_prepare(INCIDENT, True), self.prepared)

    def test_confirmation_must_be_boolean_true(self):
        for value in (None, False, 'true', 1):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                self.w.confirmed_prepare(INCIDENT, value)

    def test_other_incident_or_incomplete_prepare_cannot_continue(self):
        for changes in ({'incident': 'OTHER'}, {'status': 'failed'}, {'mode': 'claim'}):
            self.prepare_path.write_text(json.dumps({'output': dict(self.prepared, **changes)}))
            with self.assertRaises(RuntimeError):
                self.w.confirmed_prepare(INCIDENT, True)

    def run_cutover(self, source=None, during_change=False, crud_change=False, error_change=False, fence_error=None):
        before = snapshot()
        after = copy.deepcopy(before)
        after['subscription']['subenabled'] = False
        after['workers'] = 0
        if during_change:
            after['tables']['owners']['sha256'] = 'changed-during-disable'
        if error_change:
            after['errors']['apply_error_count'] += 1
        self.w.inspect = Mock(side_effect=[before, after])
        self.w.transition_checks = Mock(return_value={'aws': {'status': 'ACCOUNT_FENCED', 'role': 'petclinic_app'}, 'azure': {}}, side_effect=fence_error)
        self.w.source_snapshot = Mock(return_value=source or {'status': 'OBSERVED', 'tables': {}})
        self.w.command = Mock(return_value='')
        self.w.secret = Mock(return_value='credential-not-printed')
        self.w.sql = Mock(return_value=True)
        self.w.probe['data_snapshot'] = Mock(return_value={'owners': 'changed'} if crud_change else before['tables'])
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.w.main()
        return json.loads(output.getvalue())

    def test_corrected_current_baseline_is_used_and_original_prepare_preserved(self):
        original = self.prepare_path.read_bytes()
        result = self.run_cutover()
        self.assertTrue(result['ready_for_app'])
        self.assertTrue(result['manual_comparison_confirmed'])
        self.assertEqual(original, self.prepare_path.read_bytes())
        self.w.source_snapshot.assert_not_called()
        self.assertEqual(result['aws_write_fencing'], 'ACCOUNT_FENCED')
        self.w.transition_checks.assert_called_once()
        self.assertIn('ALTER SUBSCRIPTION', self.w.sql.call_args_list[0].args[0])
        self.assertEqual(self.w.sql.call_count, 2)
        self.assertFalse(any("INSERT INTO" in c.args[0] or "DELETE FROM" in c.args[0] for c in self.w.sql.call_args_list))
        # 완료 기록이 있으면 DB 변경을 반복하지 않는다.
        with contextlib.redirect_stdout(io.StringIO()):
            self.w.main()
        self.assertEqual(self.w.sql.call_count, 2)
        self.assertFalse(any("INSERT INTO" in c.args[0] or "DELETE FROM" in c.args[0] for c in self.w.sql.call_args_list))

    def test_cutover_rechecks_account_without_fetching_business_data(self):
        result = self.run_cutover(source={'status': 'UNCONFIRMED'})
        self.w.source_snapshot.assert_not_called()
        self.assertTrue(result['ready_for_app'])
        self.assertTrue(all(call.args[0][0] != 'docker' for call in self.w.command.call_args_list))

    def test_failed_account_recheck_blocks_subscription_disable(self):
        with self.assertRaisesRegex(RuntimeError, 'AWS'):
            self.run_cutover(fence_error=RuntimeError('AWS 계정 차단 해제 감지'))
        self.w.sql.assert_not_called()
        self.assertFalse(hasattr(self.w, "crud"))

    def test_changed_during_disable_blocks_sequences_and_app_handoff(self):
        with self.assertRaisesRegex(RuntimeError, '데이터 변경'):
            self.run_cutover(during_change=True)
        self.assertEqual(self.w.sql.call_count, 1)
        self.assertFalse(hasattr(self.w, "crud"))

    def test_new_replication_error_blocks_sequence_changes(self):
        with self.assertRaisesRegex(RuntimeError, '복제 오류'):
            self.run_cutover(error_change=True)
        self.assertEqual(self.w.sql.call_count, 1)
        self.assertFalse(hasattr(self.w, "crud"))

    def test_changed_after_sequence_cannot_issue_app_handoff(self):
        with self.assertRaisesRegex(RuntimeError, '시퀀스 보정 이후'):
            self.run_cutover(crud_change=True)
        record = json.loads((self.w.ROOT / (INCIDENT + '-cutover')).read_text())
        self.assertNotIn('output', record)

    def test_other_active_incident_blocks_before_db_calls(self):
        (self.w.ROOT / 'active-incident').write_text('OTHER')
        self.w.command = Mock()
        with self.assertRaisesRegex(RuntimeError, '다른 사고번호'):
            self.w.main()
        self.w.command.assert_not_called()

    def test_source_snapshot_is_read_only_without_session_inspection(self):
        self.w.CONFIG['source_db_host'] = 'aws-db'
        self.w.secret = Mock(side_effect=['petclinic', 'not-printed'])
        self.w.inspect = Mock(return_value={'tables': {}})
        self.w.sql = Mock()
        self.assertEqual(self.w.source_snapshot()['status'], 'OBSERVED')
        self.w.sql.assert_not_called()

    def test_claim_keeps_incident_lock_without_network_backup(self):
        self.w.CONFIG = {'incident': INCIDENT, 'mode': 'claim'}
        self.w.command = Mock()
        (self.w.ROOT / (INCIDENT + '-claim')).unlink()
        with contextlib.redirect_stdout(io.StringIO()):
            self.w.main()
        self.assertTrue((self.w.ROOT / (INCIDENT + '-claim')).is_file())
        self.assertFalse((self.w.ROOT / (INCIDENT + '-network-before.json')).exists())
        self.w.command.assert_not_called()


class LambdaFlow(unittest.TestCase):
    def setUp(self):
        self.m = lambda_module()
        self.m.remote_job = Mock(return_value=None)

    def test_missing_confirmation_never_submits_remote_job(self):
        for value in (None, False, 'true', 1):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.m.handler({'incident': INCIDENT, 'mode': 'cutover',
                                'manual_comparison_confirmed': value}, None)
        self.m.remote_job.assert_not_called()

    def test_cutover_polls_same_remote_request_without_manual_hash_or_expiry(self):
        request = {'incident': INCIDENT, 'mode': 'cutover', 'manual_comparison_confirmed': True, 'preflight_confirmed': True, 'preflight_id': 'preflight-test'}
        first = self.m.handler(request, None)
        self.m.handler(first['request'], None)
        self.assertEqual(self.m.remote_job.call_args_list[0], self.m.remote_job.call_args_list[1])
        self.assertNotIn("network", self.m.remote_job.call_args.args[0])

    def test_prepare_only_claims_incident_then_queries_data(self):
        self.m.remote_job.side_effect = [None, {'status': 'ok'}, None]
        request = {'incident': INCIDENT, 'mode': 'prepare'}
        first = self.m.handler(request, None)
        self.m.handler(first['request'], None)
        modes = [call.args[0]['mode'] for call in self.m.remote_job.call_args_list]
        self.assertEqual(modes, ['claim', 'claim', 'prepare'])
        for call in self.m.remote_job.call_args_list:
            self.assertNotIn('backup', call.args[0])
            self.assertNotIn('network', call.args[0])

    def test_completed_db_cutover_is_connected_to_app_step(self):
        text = (ROOT / 'workflow.json.tftpl').read_text().replace('${lambda_arn}', 'lambda-test')
        states = json.loads(text)['States']
        self.assertEqual(states['Result']['Choices'][0]['Next'], 'ReviewAppStart')
        self.assertEqual(states['AppHandoff']['Parameters']['mode'], 'start_app')
        self.assertEqual(states['AppHandoff']['Next'], 'RunDbStep')


class HandoffFlow(unittest.TestCase):
    def test_old_receipt_requires_live_disabled_subscription_not_an_expiry(self):
        module = load('handoff_test', ROOT / 'src/verify_db_handoff.py')
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'active-incident').write_text(INCIDENT)
            receipt = {'output': {'handoff_id': 'handoff-test', 'ready_for_app': True,
                       'subscription_disabled': True, 'workers': 0, 'sequence_corrected': True,
                       'observed_at': 1}}
            (root / (INCIDENT + '-cutover')).write_text(json.dumps(receipt))
            with patch.object(module, 'Path', return_value=root), patch.object(module.sys, 'argv', [
                    'verify', INCIDENT, 'handoff-test', 'sample-kc-dev-db-1.postgres.database.azure.com',
                    'petclinic']), patch.dict(os.environ, {
                    'SPRING_DATASOURCE_USERNAME': 'petclinic', 'SPRING_DATASOURCE_PASSWORD': 'not-printed'}):
                with patch.object(module.subprocess, 'run', return_value=types.SimpleNamespace(
                        returncode=0, stdout='{"disabled":true,"workers":0}')):
                    module.main()
                with patch.object(module.subprocess, 'run', return_value=types.SimpleNamespace(
                        returncode=0, stdout='{"disabled":false,"workers":1}')):
                    with self.assertRaises(RuntimeError):
                        module.main()


class OperatorFlow(unittest.TestCase):
    def test_continue_invokes_approval_without_starting_new_execution(self):
        tool = load('operator_test', ROOT / 'tools/operator.py')
        execution = 'arn:aws:states:us-east-1:723926525504:execution:petclinic-db-failover:test'
        with tempfile.TemporaryDirectory() as folder:
            old = Path.cwd()
            try:
                os.chdir(folder)
                args = types.SimpleNamespace(value=execution)
                response = {'execution_arn': execution, 'status': 'resume_requested'}
                def aws(args, *parts):
                    if parts[0] == 'sts':
                        return {'Account': '723926525504'}
                    self.assertEqual(parts[:2], ('lambda', 'invoke'))
                    payload = json.loads(Path(parts[-2].removeprefix('fileb://')).read_text())
                    self.assertEqual(payload, {'execution_arn': execution, 'decision': 'approve'})
                    Path(parts[-1]).write_text(json.dumps(response))
                    return {'StatusCode': 200}
                with patch.object(tool, 'aws_json', side_effect=aws) as call, contextlib.redirect_stdout(io.StringIO()):
                    tool.continue_execution(args)
                    self.assertFalse(Path('cutover.json').exists())
                    self.assertEqual(json.loads(Path('comparison-decision.json').read_text()), response)
                    with self.assertRaises(FileExistsError):
                        tool.continue_execution(args)
                    self.assertFalse(any(c.args[1] == 'stepfunctions' for c in call.call_args_list))
            finally:
                os.chdir(old)


if __name__ == '__main__':
    unittest.main()
