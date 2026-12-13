"""AWS DB 접속 없이 전용 계정 차단 순서와 실패 시 전환 중단을 검증한다."""
import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from test_manual_flow import worker, INCIDENT


def state(login=True, sessions=2, prepared=0):
    return {'database': 'petclinic', 'admin': 'petclinic',
            'role': {'name': 'petclinic_app', 'oid': 123, 'can_login': login, 'privileged': False},
            'sessions': sessions, 'prepared_transactions': prepared}


class AccountFence(unittest.TestCase):
    def setUp(self):
        self.w = worker()
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.w.ROOT = Path(self.temp.name)
        self.w.CONFIG = {'incident': INCIDENT, 'source_db_host': 'aws-db'}
        self.w.source_env = Mock(return_value={'PGUSER': 'petclinic'})
        self.w.sql = Mock(side_effect=[True, [True, True]])

    def audit(self):
        path = self.w.ROOT / (INCIDENT + '-aws-account-before.json')
        path.write_text(json.dumps(state()['role']))
        return path

    def test_commits_nologin_before_terminating_all_proxy_pool_sessions(self):
        self.w.account_state = Mock(side_effect=[state(), state(False, 0)])
        result = self.w.fence_account(terminate=True)
        calls = self.w.sql.call_args_list
        self.assertIn('ALTER ROLE petclinic_app NOLOGIN; COMMIT;', calls[0].args[0])
        self.assertIn('pg_terminate_backend(pid,5000)', calls[1].args[0])
        self.assertIn("usename='petclinic_app'", calls[1].args[0])
        self.assertNotIn('client_addr', calls[1].args[0])
        self.assertNotIn('datname=', calls[1].args[0])
        self.assertTrue(all(c.kwargs['write'] for c in calls))
        self.assertEqual(result['sessions'], 0)
        self.assertFalse(result['sg_changed'])
        self.assertTrue(json.loads(self.audit_path.read_text())['can_login'])

    @property
    def audit_path(self):
        return self.w.ROOT / (INCIDENT + '-aws-account-before.json')

    def test_already_disabled_account_does_not_issue_alter_role(self):
        self.w.account_state = Mock(side_effect=[state(False), state(False, 0)])
        self.w.sql.side_effect = [[True, True]]
        self.w.fence_account(terminate=True)
        self.assertEqual(self.w.sql.call_count, 1)
        self.assertNotIn('ALTER ROLE', self.w.sql.call_args.args[0])

    def test_failed_termination_stops_without_restoring_login(self):
        self.w.account_state = Mock(return_value=state())
        self.w.sql.side_effect = [True, [True, False]]
        with self.assertRaisesRegex(RuntimeError, '종료 미확인'):
            self.w.fence_account(terminate=True)
        self.assertFalse(any(' LOGIN;' in c.args[0] for c in self.w.sql.call_args_list))

    def test_inflight_connection_is_terminated_and_rechecked(self):
        self.w.account_state = Mock(side_effect=[state(), state(False, 1), state(False, 0)])
        self.w.sql.side_effect = [True, [True], [True]]
        with patch.object(self.w.time, 'sleep'):
            self.w.fence_account(terminate=True)
        self.assertEqual(self.w.sql.call_count, 3)

    def test_residual_sessions_or_prepared_transactions_cannot_pass(self):
        for sessions, prepared in [(1, 0), (0, 1)]:
            with self.subTest(sessions=sessions, prepared=prepared):
                self.w.account_state = Mock(side_effect=[state()] + [state(False, sessions, prepared)] * 5)
                self.w.sql = Mock(side_effect=[True] + [[True]] * 5)
                with patch.object(self.w.time, 'sleep'), self.assertRaisesRegex(RuntimeError, '차단·잔여'):
                    self.w.fence_account(terminate=True)

    def test_approval_recheck_is_read_only_and_preserves_original_audit(self):
        path = self.audit()
        original = path.read_bytes()
        self.w.account_state = Mock(return_value=state(False, 0))
        self.w.fence_account(terminate=False)
        self.w.sql.assert_not_called()
        self.assertEqual(path.read_bytes(), original)

    def test_reenabled_login_sessions_or_prepared_block_after_approval(self):
        self.audit()
        for s in [state(True, 0), state(False, 1), state(False, 0, 1)]:
            with self.subTest(state=s):
                self.w.account_state = Mock(return_value=s)
                with self.assertRaises(RuntimeError):
                    self.w.fence_account(terminate=False)
        self.w.sql.assert_not_called()

    def test_missing_audit_or_recreated_role_cannot_pass_recheck(self):
        self.w.account_state = Mock(return_value=state(False, 0))
        with self.assertRaisesRegex(RuntimeError, '기록이 없습니다'):
            self.w.fence_account(terminate=False)
        self.audit()
        s=state(False, 0);s['role']['oid']=456
        self.w.account_state = Mock(return_value=s)
        with self.assertRaisesRegex(RuntimeError, '현재 계정'):
            self.w.fence_account(terminate=False)
        self.w.sql.assert_not_called()

    def test_missing_privileged_or_wrong_identity_never_mutates_roles(self):
        cases=[]
        for key, value in [('role', None), ('database', 'wrong'), ('admin', 'petclinic_app')]:
            s=state();s[key]=value;cases.append(s)
        s=state();s['role']['privileged']=True;cases.append(s)
        s=state();s['role']['name']='petclinic';cases.append(s)
        for s in cases:
            self.w.account_state=Mock(return_value=s)
            with self.subTest(state=s), self.assertRaises(RuntimeError):
                self.w.fence_account(terminate=True)
        self.w.sql.assert_not_called()

    def test_database_unreachable_never_reports_fenced(self):
        self.w.account_state=Mock(side_effect=RuntimeError('unreachable'))
        with self.assertRaises(RuntimeError):
            self.w.fence_account(terminate=True)
        self.w.sql.assert_not_called()

    def test_admin_or_replication_target_input_is_rejected_before_sql(self):
        w=worker();w.CONFIG={'source_workload_user':'petclinic'};w.secret=Mock();w.sql=Mock()
        for target in ['petclinic','petclinic_azure','petclinic_app; DROP ROLE x']:
            w.CONFIG['source_workload_user']=target
            with self.subTest(target=target), self.assertRaises(RuntimeError):w.source_env()
        w.secret.assert_not_called();w.sql.assert_not_called()


class SplitFenceFlow(unittest.TestCase):
    """DB 계정 차단 승인 전에는 업무 데이터 조회를 수행하지 않는지 확인한다."""
    def setUp(self):
        self.w = worker()
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.w.ROOT = Path(self.temp.name)
        self.w.CONFIG = {'incident': INCIDENT, 'mode': 'fence', 'source_db_host': 'aws-db'}
        (self.w.ROOT / (INCIDENT + '-claim')).write_text('{}')
        self.w.command = Mock()
        self.w.secret = Mock(return_value='not-printed')
        self.w.inspect = Mock()
        self.w.source_snapshot = Mock()
        self.w.fence_account = Mock(return_value={'role': 'petclinic_app', 'status': 'ACCOUNT_FENCED',
                                                  'login_disabled': True, 'sessions': 0, 'prepared_transactions': 0})

    def test_fence_stops_before_source_or_azure_table_queries(self):
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.w.main()
        result = json.loads(out.getvalue())
        self.assertEqual(result['mode'], 'fence')
        self.assertEqual(result['account_fence']['sessions'], 0)
        self.w.fence_account.assert_called_once_with(terminate=True)
        self.w.inspect.assert_not_called()
        self.w.source_snapshot.assert_not_called()
        self.w.secret.assert_not_called()

    def test_comparison_after_approval_only_rechecks_existing_fence(self):
        import contextlib
        import io
        from test_manual_flow import snapshot
        self.w.CONFIG.update(mode='prepare', aws_fence_confirmed=True)
        (self.w.ROOT / (INCIDENT + '-fence')).write_text(json.dumps({'output': {
            'status': 'ok', 'incident': INCIDENT, 'mode': 'fence',
            'account_fence': {'role': 'petclinic_app', 'status': 'ACCOUNT_FENCED'}}}))
        before = snapshot()
        self.w.inspect.return_value = before
        self.w.target_gate = Mock()
        self.w.source_snapshot.return_value = {'status': 'OBSERVED', 'tables': before['tables']}
        self.w.sql = Mock(return_value=None)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.w.main()
        self.assertEqual(json.loads(out.getvalue())['mode'], 'prepare')
        self.w.fence_account.assert_called_once_with(terminate=False)
        self.w.source_snapshot.assert_called_once()
