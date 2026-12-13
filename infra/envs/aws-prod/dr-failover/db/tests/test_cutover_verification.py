"""DB 쓰기 테스트 없이 전환 검증 지표와 CloudWatch 구조화 로그를 확인한다."""
import contextlib
import base64
import tempfile
from pathlib import Path
import copy
import io
import json
import os
import unittest
from unittest.mock import Mock, patch

import test_manual_flow as manual


class VerificationReports(unittest.TestCase):
    def setUp(self):
        self.w=manual.worker()
        self.before=manual.snapshot()
        self.after=copy.deepcopy(self.before)
        self.after['subscription']['subenabled']=False
        self.after['workers']=0

    def test_stop_report_shows_counts_error_counters_deltas_and_workers(self):
        r=self.w.subscription_stop_report(self.before,self.after)
        self.assertEqual(r['status'],'PASSED')
        self.assertEqual((r['workers_before'],r['workers_after']),(1,0))
        self.assertEqual(r['errors_before']['apply_error_count'],2)
        self.assertEqual(r['error_delta'],{'apply_error_count':0,'sync_error_count':0})
        self.assertEqual(r['tables'][0],{'table':'owners','before_count':21,'after_count':21,'match':True})
        self.assertNotIn('sha256',json.dumps(r))

    def test_equal_counts_changed_content_or_new_error_is_a_failure(self):
        self.after['tables']['owners']['sha256']='changed'
        r=self.w.subscription_stop_report(self.before,self.after)
        self.assertEqual(r['status'],'FAILED');self.assertEqual(r['different_tables'],['owners'])
        self.after['tables']=copy.deepcopy(self.before['tables'])
        self.after['errors']['apply_error_count']=3
        r=self.w.subscription_stop_report(self.before,self.after)
        self.assertEqual(r['status'],'FAILED');self.assertEqual(r['error_delta']['apply_error_count'],1)

    def test_missing_statistics_are_not_reported_as_success(self):
        self.after['errors']=None
        r=self.w.subscription_stop_report(self.before,self.after)
        self.assertFalse(r['error_stats_unchanged']);self.assertEqual(r['status'],'FAILED')

    def fixture(self):
        f=manual.WorkerFlow('runTest');f.setUp();self.addCleanup(f.doCleanups);return f

    def test_cutover_keeps_post_sequence_comparison_and_handoff_without_crud(self):
        f=self.fixture();result=f.run_cutover()
        self.assertTrue(result['handoff_id']);self.assertTrue(result['ready_for_app'])
        self.assertEqual(result['verification']['after_sequence']['status'],'PASSED')
        self.assertFalse(result['verification']['automatic_crud_tested'])
        self.assertFalse(result['verification']['schema_checks_performed'])
        self.assertFalse(hasattr(f.w,'crud'));self.assertFalse(hasattr(f.w,'validate_schema'))
        self.assertEqual(f.w.sql.call_count,2)
        for c in f.w.sql.call_args_list:
            self.assertNotIn('INSERT INTO',c.args[0]);self.assertNotIn('has_sequence_privilege',c.args[0])

    def test_failed_stop_or_post_sequence_check_preserves_diagnostics_without_handoff(self):
        for kwargs,stage in [({'during_change':True},'subscription_stop'),({'error_change':True},'subscription_stop'),({'crud_change':True},'after_sequence')]:
            f=self.fixture()
            with self.subTest(kwargs=kwargs),self.assertRaises(RuntimeError):f.run_cutover(**kwargs)
            self.assertEqual(f.w.VERIFICATION[stage]['status'],'FAILED')
            marker=json.loads((f.w.ROOT/(manual.INCIDENT+'-cutover')).read_text())
            self.assertNotIn('output',marker)


class AppVerificationReport(unittest.TestCase):
    def test_app_start_receipt_needs_no_removed_schema_or_crud_fields(self):
        m=manual.load('app_verification_test',manual.ROOT/'src/app_worker.py')
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);script=root/'start-dr.sh'
            script.write_text('# DB_DR_APP_START_V1\n');script.with_name('verify_db_handoff.py').write_text('pass\n')
            (root/'active-incident').write_text(manual.INCIDENT)
            report={'subscription_stop':{'status':'PASSED'},'after_sequence':{'status':'PASSED'}}
            receipt={'handoff_id':'handoff-test','ready_for_app':True,'subscription_disabled':True,'workers':0,'sequence_corrected':True,'verification':report}
            (root/(manual.INCIDENT+'-cutover')).write_text(json.dumps({'output':receipt}))
            m.ROOT=root;m.CONFIG={'incident':manual.INCIDENT,'mode':'start_app','handoff_id':'handoff-test','app_start_confirmed':True}
            m.SUPPORT={n:base64.b64encode(b'pass\n').decode() for n in ['patch_start_dr.py','verify_db_handoff.py']}
            m.run=Mock(return_value='')
            def path(*args):
                return script if args==('/opt/petclinic-dr/start-dr.sh',) else Path(*args)
            with patch.object(m,'Path',side_effect=path),contextlib.redirect_stdout(io.StringIO()) as out:m.main()
            result=json.loads(out.getvalue())
            self.assertEqual(result['verification'],report)
            self.assertEqual(result['db_handoff_id'],'handoff-test')
            self.assertNotIn('validation',result)
            self.assertFalse(result['api_write_tested'])


class LambdaVerificationLog(unittest.TestCase):
    def test_success_and_remote_failure_log_metrics_not_raw_errors(self):
        for success in [True,False]:
            with self.subTest(success=success):
                m=manual.lambda_module();config={'incident':manual.INCIDENT,'mode':'cutover'}
                result={'incident':manual.INCIDENT,'mode':'cutover','status':'ok' if success else 'failed',
                        'handoff_id':'handoff-test' if success else None,'verification':{'subscription_stop':{'status':'PASSED' if success else 'FAILED','workers_after':0}},'reason':'private-sql-value','password':'private-password'}
                remote={'tags':{'requestHash':m.digest(dict(config,source_db_host='aws-db'))},'properties':{'instanceView':{'executionState':'Succeeded' if success else 'Failed','exitCode':0 if success else 1,'output':json.dumps(result)}}}
                m.arm=Mock(return_value=remote)
                with patch.dict(os.environ,{'SOURCE_DB_HOST':'aws-db'}),contextlib.redirect_stdout(io.StringIO()) as out:
                    if success:self.assertEqual(m.remote_job(config),result)
                    else:
                        with self.assertRaises(RuntimeError):m.remote_job(config)
                logged=json.loads(out.getvalue())
                self.assertEqual(logged['event'],'db_dr_verification')
                self.assertEqual(logged['verification'],result['verification'])
                self.assertNotIn('private-password',out.getvalue());self.assertNotIn('private-sql-value',out.getvalue())
