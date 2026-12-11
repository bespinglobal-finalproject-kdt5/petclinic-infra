"""DB 전환 완료와 앱 기동 허가를 분리하고 이전 승인 재사용을 막는지 검증한다."""
import contextlib
import io
import json
import unittest
from unittest.mock import Mock

from test_console_approval import approval_module, execution_and_events, EXECUTION, TOKEN
from test_manual_flow import ROOT, INCIDENT, load, lambda_module


class AppApproval(unittest.TestCase):
    def setUp(self):
        self.m=approval_module();execution,events=execution_and_events()
        self.summary={'ready_for_app':True,'subscription_disabled':True,'workers':0,'sequence_corrected':True,'was_started':False,'verification':{}}
        events[0]['stateEnteredEventDetails']={'name':'WaitForAppStartApproval','input':json.dumps({'incident':INCIDENT,'handoff_id':'handoff-test','app_start':self.summary})}
        params=json.loads(events[1]['taskScheduledEventDetails']['parameters'])
        params['Payload']['mode']='await_app_start'
        events[1]['taskScheduledEventDetails']['parameters']=json.dumps(params)
        self.m.states.describe_execution.return_value=execution
        self.m.states.get_paginator.return_value.paginate.return_value=[{'events':events}]

    def test_inspect_shows_db_readiness_without_starting_apps(self):
        result=self.m.handler({'execution_arn':EXECUTION,'decision':'inspect'},None)
        self.assertEqual(result['stage'],'app_start');self.assertEqual(result['app_start'],self.summary)
        self.m.states.send_task_success.assert_not_called()
        self.assertNotIn(TOKEN,json.dumps(result))

    def test_app_start_approval_resumes_only_current_wait(self):
        result=self.m.handler({'execution_arn':EXECUTION,'decision':'approve','stage':'app_start'},None)
        call=self.m.states.send_task_success.call_args.kwargs
        self.assertEqual(call['taskToken'],TOKEN)
        self.assertEqual(json.loads(call['output'])['stage'],'app_start')
        self.assertTrue(json.loads(call['output'])['approved'])
        self.assertEqual(result['status'],'resume_requested')
        self.m.states.start_execution.assert_not_called()

    def test_previous_approval_events_cannot_start_apps(self):
        for stage in [None,'comparison','preflight']:
            event={'execution_arn':EXECUTION,'decision':'approve'}
            if stage:event['stage']=stage
            with self.subTest(stage=stage),self.assertRaises(ValueError):self.m.handler(event,None)
        self.m.states.send_task_success.assert_not_called()

    def test_reject_does_not_start_apps_or_restore_db(self):
        self.m.handler({'execution_arn':EXECUTION,'decision':'reject','stage':'app_start'},None)
        self.assertFalse(json.loads(self.m.states.send_task_success.call_args.kwargs['output'])['approved'])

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
