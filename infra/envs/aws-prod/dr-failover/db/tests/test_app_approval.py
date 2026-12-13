"""DB 전환 완료와 앱 기동 허가를 분리하고 이전 승인 재사용을 막는지 검증한다."""
import contextlib
import io
import json
import unittest
from unittest.mock import Mock

from test_manual_flow import ROOT, INCIDENT, load, lambda_module

EXECUTION = 'arn:aws:states:us-east-1:723926525504:execution:petclinic-dr-failover-start:DR-test'
TOKEN = 'private-callback-token'


class AppApproval(unittest.TestCase):





    def test_workflow_cannot_skip_app_approval_after_cutover(self):
        s=json.loads((ROOT/'workflow.json.tftpl').read_text())['States']
        self.assertEqual(s['Result']['Choices'][0]['Next'],'ReviewAppStart')
        self.assertEqual(s['ReviewAppStart']['Next'],'WaitForAppStartApproval')
        self.assertEqual(s['WaitForAppStartApproval']['Next'],'AppStartDecision')
        self.assertEqual(s['AppStartDecision']['Choices'][0]['Next'],'AppHandoff')
        self.assertEqual(s['AppStartDecision']['Default'],'AppStartRejected')
        self.assertTrue(s['AppHandoff']['Parameters']['app_start_confirmed'])

    def test_lambda_registration_does_not_call_azure_or_leak_token(self):
        m=lambda_module();m.remote_job=Mock()
        result=m.handler({'incident':INCIDENT,'mode':'await_app_start','execution_arn':EXECUTION,'task_token':TOKEN},None)
        self.assertEqual(result['status'],'waiting_for_app_start_approval')
        self.assertNotIn(TOKEN,json.dumps(result));m.remote_job.assert_not_called()

    def test_lambda_and_worker_reject_missing_or_nonboolean_approval(self):
        for value in [None,False,'true',1]:
            m=lambda_module();m.remote_job=Mock()
            with self.subTest(value=value),self.assertRaises(ValueError):
                m.handler({'incident':INCIDENT,'mode':'start_app','handoff_id':'handoff-test','app_start_confirmed':value},None)
            m.remote_job.assert_not_called()
            w=load('app_approval_test',ROOT/'src/app_worker.py');w.CONFIG={'incident':INCIDENT,'mode':'start_app','app_start_confirmed':value};w.run=Mock()
            with self.assertRaises(RuntimeError):w.main()
            w.run.assert_not_called()
