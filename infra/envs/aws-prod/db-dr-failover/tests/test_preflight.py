"""추가 조회 두 항목과 두 번째 승인 없이 전환할 수 없는지 모의 검증한다."""
import contextlib
import copy
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock

from test_manual_flow import worker, snapshot, INCIDENT, lambda_module
from test_console_approval import approval_module, execution_and_events, EXECUTION, TOKEN


class Preflight(unittest.TestCase):
    def setUp(self):
        self.w=worker();self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.w.ROOT=Path(self.temp.name);self.w.CONFIG={'incident':INCIDENT}
        self.w.fence_account=Mock(return_value={'status':'ACCOUNT_FENCED','sessions':0,'prepared_transactions':0})
        self.before=snapshot()
        self.w.sql=Mock(side_effect=[self.before['subscription'],self.before['relations']])

    def test_exactly_two_groups_without_data_snapshots_or_writes(self):
        self.w.inspect=Mock();self.w.probe['data_snapshot']=Mock()
        result=self.w.transition_checks({})
        self.assertEqual(set(result),{'aws','azure'})
        self.w.fence_account.assert_called_once_with(terminate=False)
        self.assertEqual(self.w.sql.call_count,2)
        self.assertTrue(all(not call.kwargs.get('write',False) for call in self.w.sql.call_args_list))
        self.w.inspect.assert_not_called();self.w.probe['data_snapshot'].assert_not_called()

    def test_account_failure_stops_before_azure_queries(self):
        self.w.fence_account.side_effect=RuntimeError('AWS sessions remain')
        with self.assertRaises(RuntimeError):self.w.transition_checks({})
        self.w.sql.assert_not_called()

    def test_missing_disabled_wrong_publication_or_unsynced_table_blocks(self):
        cases=[None,dict(self.before['subscription'],subenabled=False),dict(self.before['subscription'],subpublications=['wrong'])]
        for sub in cases:
            self.w.sql=Mock(side_effect=[sub,self.before['relations']])
            with self.subTest(sub=sub),self.assertRaises(RuntimeError):self.w.transition_checks({})
        rel=copy.deepcopy(self.before['relations']);rel[0]['state']='d'
        self.w.sql=Mock(side_effect=[self.before['subscription'],rel])
        with self.assertRaises(RuntimeError):self.w.transition_checks({})
        self.w.sql=Mock(side_effect=[self.before['subscription'],rel[1:]])
        with self.assertRaises(RuntimeError):self.w.transition_checks({})

    def test_preflight_records_only_status_and_never_disables_subscription(self):
        root=self.w.ROOT
        (root/(INCIDENT+'-claim')).write_text('{}')
        (root/(INCIDENT+'-prepare')).write_text(json.dumps({'output':{'incident':INCIDENT,'mode':'prepare','status':'ok','account_fence':{'status':'ACCOUNT_FENCED','role':'petclinic_app'}}}))
        self.w.CONFIG={'incident':INCIDENT,'mode':'preflight','manual_comparison_confirmed':True}
        self.w.command=Mock();self.w.secret=Mock(return_value='not-printed');self.w.inspect=Mock();self.w.crud=Mock()
        with contextlib.redirect_stdout(io.StringIO()) as out:self.w.main()
        result=json.loads(out.getvalue());self.assertEqual(set(result['preflight']),{'aws','azure'})
        self.assertTrue(result['preflight_id']);self.w.inspect.assert_not_called();self.w.crud.assert_not_called()
        self.assertFalse(any('ALTER' in c.args[0] for c in self.w.sql.call_args_list))

    def test_cutover_requires_second_confirmation_matching_incident_and_result(self):
        record={'output':{'status':'ok','incident':INCIDENT,'mode':'preflight','preflight_id':'internal-id'}}
        (self.w.ROOT/(INCIDENT+'-preflight')).write_text(json.dumps(record))
        for confirm,value in [(False,'internal-id'),(True,'wrong'),('true','internal-id')]:
            with self.subTest(confirm=confirm),self.assertRaises(RuntimeError):self.w.confirmed_preflight(INCIDENT,confirm,value)
        self.w.confirmed_preflight(INCIDENT,True,'internal-id')

    def test_lambda_rejects_cutover_without_second_confirmation(self):
        m=lambda_module();m.remote_job=Mock()
        with self.assertRaises(ValueError):m.handler({'incident':INCIDENT,'mode':'cutover','manual_comparison_confirmed':True},None)
        m.remote_job.assert_not_called()


class PreflightApproval(unittest.TestCase):
    def setUp(self):
        self.m=approval_module()
        self.execution,self.events=execution_and_events()
        self.m.states.describe_execution.return_value=self.execution
        self.events[0]['stateEnteredEventDetails']={'name':'WaitForPreflightApproval','input':json.dumps({'incident':INCIDENT,'preflight':{'aws':{'sessions':0},'azure':{'ready':True}},'preflight_id':'internal-id'})}
        parameters=json.loads(self.events[1]['taskScheduledEventDetails']['parameters'])
        parameters['Payload']['mode']='await_preflight'
        self.events[1]['taskScheduledEventDetails']['parameters']=json.dumps(parameters)
        self.m.states.get_paginator.return_value.paginate.return_value=[{'events':self.events}]

    def test_second_stage_approval_uses_current_token(self):
        result=self.m.handler({'execution_arn':EXECUTION,'decision':'approve','stage':'preflight'},None)
        payload=json.loads(self.m.states.send_task_success.call_args.kwargs['output'])
        self.assertEqual(payload['stage'],'preflight');self.assertTrue(payload['approved']);self.assertEqual(result['stage'],'preflight')
        self.assertEqual(self.m.states.send_task_success.call_args.kwargs['taskToken'],TOKEN)

    def test_first_stage_retry_cannot_approve_second_stage(self):
        with self.assertRaises(ValueError):self.m.handler({'execution_arn':EXECUTION,'decision':'approve'},None)
        self.m.states.send_task_success.assert_not_called()

    def test_second_stage_inspect_does_not_require_stage_or_resume(self):
        result=self.m.handler({'execution_arn':EXECUTION,'decision':'inspect'},None)
        self.assertEqual(set(result['preflight']),{'aws','azure'});self.assertEqual(result['stage'],'preflight')
        self.m.states.send_task_success.assert_not_called()

    def test_reject_preflight_does_not_resume_cutover_or_rollback(self):
        result=self.m.handler({'execution_arn':EXECUTION,'decision':'reject','stage':'preflight'},None)
        self.assertEqual(result['status'],'rejection_sent')
        payload=json.loads(self.m.states.send_task_success.call_args.kwargs['output'])
        self.assertFalse(payload['approved']);self.assertEqual(payload['stage'],'preflight')
