"""팀원 런북의 서비스 검증·DNS 승인/변경·외부 확인을 실제 호출 없이 검증한다."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import MagicMock, Mock, patch

ROOT = Path(__file__).resolve().parents[1]
IP = '4.230.17.213'
DOMAIN = 'mission-critical.site'
ZONE = 'ZTEST'


def load_traffic():
    read, write = MagicMock(), MagicMock()
    boto = types.ModuleType('boto3')
    boto.client = Mock(side_effect=[read, write])
    config = types.ModuleType('botocore.config')
    config.Config = lambda **values: values
    with patch.dict(sys.modules, {'boto3': boto, 'botocore': types.ModuleType('botocore'), 'botocore.config': config}), patch.dict(os.environ, {'DOMAIN': DOMAIN, 'HOSTED_ZONE_ID': ZONE}):
        spec = importlib.util.spec_from_file_location('traffic_test', ROOT / 'traffic_switch.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    return module, read, write, boto


class TrafficTests(unittest.TestCase):
    def setUp(self):
        self.m, self.read, self.write, self.boto = load_traffic()
        self.before = [
            {'Name': DOMAIN + '.', 'Type': 'A', 'AliasTarget': {'HostedZoneId': 'ZCLOUDFRONT', 'DNSName': 'original.cloudfront.net.', 'EvaluateTargetHealth': False}},
            {'Name': DOMAIN + '.', 'Type': 'AAAA', 'TTL': 300, 'ResourceRecords': [{'Value': '2001:db8::1'}]}
        ]
        self.read.get_paginator.return_value.paginate.return_value = [{'ResourceRecordSets': self.before}]
        self.data = {'incident_id': 'DR-test', 'backup': {'domain': DOMAIN, 'zone_id': ZONE, 'before': copy.deepcopy(self.before)},
                     'service': {'ready': True, 'gateway_public_ip': IP}}
        self.data['dns'] = self.m.plan_dns(self.data)
        self.data['dns_approval'] = {'approved': True, 'stage': 'dns', 'incident': 'DR-test',
                                     'plan_sha256': self.data['dns']['sha256']}
        self.m.https_checks = Mock(return_value={'web': {'http_status': 200}})
        self.write.change_resource_record_sets.return_value = {'ChangeInfo': {'Id': '/change/test'}}

    def test_merged_tasks_preserve_approval_context_and_poll_operation(self):
        self.data.update(expected_ip=IP, health_deadline=9999999999)
        pending = {'ready': False, 'gateway_public_ip': IP, 'operation_url': 'https://management.azure.com/poll'}
        ready = {**pending, 'ready': True, 'operation_url': None}
        self.m.gateway_check = Mock(side_effect=[pending, ready])
        first = self.m.handler({'action': 'traffic_service_check', 'data': self.data}, None)
        second = self.m.handler({'action': 'traffic_service_check', 'data': first}, None)
        self.assertEqual(self.m.gateway_check.call_args.args[0]['operation_url'], pending['operation_url'])
        planned = self.m.handler({'action': 'traffic_plan_dns', 'data': second}, None)
        self.assertEqual(planned['backup'], self.data['backup'])
        self.assertEqual(planned['service'], ready)
        self.assertEqual(planned['dns'], self.data['dns'])
        changed = self.m.handler({'action': 'traffic_change_dns', 'data': planned}, None)
        self.assertEqual(changed['dns_change']['change_id'], '/change/test')
        self.assertEqual(changed['dns_approval'], self.data['dns_approval'])
        self.read.get_change.return_value = {'ChangeInfo': {'Status': 'INSYNC'}}
        self.assertTrue(self.m.handler({'action': 'traffic_poll_dns', 'data': changed}, None)['ready'])
        self.write.change_resource_record_sets.assert_called_once()

    def test_graph_merges_only_result_passes_and_retains_approval_and_waits(self):
        states = json.loads((ROOT / 'workflow.json.tftpl').read_text())['States']
        for removed in ('AzureServiceResult', 'Route53TrafficResult', 'PrepareDnsPropagationCheck'):
            self.assertNotIn(removed, states)
        for state in states.values():
            for target in ([state['Next']] if 'Next' in state else []) + ([state['Default']] if 'Default' in state else []):
                self.assertTrue(target in states or target == 'Done')
            for choice in state.get('Choices', []):
                self.assertTrue(choice['Next'] in states or choice['Next'] == 'Done')
        self.assertEqual(states['AzureServiceReadyCheck']['Choices'][0]['Variable'], '$.service.ready')
        self.assertTrue(states['Route53TrafficApproval']['Resource'].endswith('.waitForTaskToken'))
        for task, nxt in [('AzureServiceTest', 'AzureServiceReadyCheck'), ('Route53TrafficPlan', 'Route53TrafficApproval'), ('Route53TrafficChange', 'Route53ChangeCheck')]:
            self.assertEqual(states[task]['Next'], nxt)
            self.assertEqual(states[task]['OutputPath'], '$.Payload')
            self.assertNotIn('ResultPath', states[task])

    def test_plan_preserves_original_delete_objects_and_ttl_60_azure_a(self):
        batch = self.data['dns']['change_batch']['Changes']
        self.assertEqual([row['ResourceRecordSet'] for row in batch[:-1]], self.before)
        self.assertEqual(batch[-1], {'Action': 'CREATE', 'ResourceRecordSet': self.m.desired(IP)})
        self.assertEqual(batch[-1]['ResourceRecordSet']['TTL'], 60)
        self.write.change_resource_record_sets.assert_not_called()

    def test_plan_uses_initial_backup_without_reading_current_dns(self):
        self.read.get_paginator.return_value.paginate.return_value = [{'ResourceRecordSets': [self.m.desired(IP)]}]
        planned = self.m.plan_dns(self.data)
        self.assertEqual(planned['change_batch']['Changes'][0]['ResourceRecordSet'], self.before[0])
        self.read.get_paginator.assert_not_called()
        self.write.change_resource_record_sets.assert_not_called()

    def test_service_not_ready_blocks_plan(self):
        self.data['service']['ready'] = False
        with self.assertRaises(ValueError):
            self.m.plan_dns(self.data)

    def test_successful_switch_is_one_batch_and_disables_sdk_write_retries(self):
        result = self.m.change_dns(self.data)
        self.assertEqual(result['change_id'], '/change/test')
        self.write.change_resource_record_sets.assert_called_once()
        call = self.write.change_resource_record_sets.call_args.kwargs
        self.assertEqual(call['HostedZoneId'], ZONE)
        self.assertEqual(call['ChangeBatch']['Changes'], self.data['dns']['change_batch']['Changes'])
        self.assertEqual(self.boto.client.call_args_list[1].kwargs['config']['retries']['total_max_attempts'], 1)

    def test_unapproved_or_stale_or_other_incident_never_changes_dns(self):
        original = copy.deepcopy(self.data['dns_approval'])
        for changes in ({'approved': False}, {'stage': 'other'}, {'incident': 'DR-other'}, {'plan_sha256': 'old'}):
            self.data['dns_approval'] = dict(original, **changes)
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.m.change_dns(self.data)
        self.write.change_resource_record_sets.assert_not_called()

    def test_approved_switch_does_not_query_dns_before_submission(self):
        self.read.get_paginator.return_value.paginate.return_value = [{'ResourceRecordSets': []}]
        self.m.change_dns(self.data)
        self.read.get_paginator.assert_not_called()
        self.write.change_resource_record_sets.assert_called_once()

    def test_route53_rejection_propagates_without_retry_or_overwrite(self):
        self.write.change_resource_record_sets.side_effect = RuntimeError('InvalidChangeBatch')
        with self.assertRaises(RuntimeError):
            self.m.change_dns(self.data)
        self.write.change_resource_record_sets.assert_called_once()

    def test_app_failure_after_approval_never_submits(self):
        self.m.https_checks.side_effect = ValueError('HTTP 502')
        with self.assertRaises(ValueError):
            self.m.change_dns(self.data)
        self.write.change_resource_record_sets.assert_not_called()

    def test_uncertain_write_is_not_resubmitted(self):
        self.write.change_resource_record_sets.side_effect = TimeoutError('unknown result')
        with self.assertRaises(TimeoutError):
            self.m.change_dns(self.data)
        self.write.change_resource_record_sets.assert_called_once()

    def test_propagation_timeout_does_not_restore_dns(self):
        self.data['dns_change'] = {'change_id': '/change/test', 'deadline': 1}
        with self.assertRaises(RuntimeError):
            self.m.handler({'action': 'traffic_poll_dns', 'data': self.data}, None)
        self.read.get_change.assert_not_called()
        self.write.change_resource_record_sets.assert_not_called()

    def test_insync_is_required(self):
        self.data['dns_change'] = {'change_id': '/change/test', 'deadline': 9999999999}
        for status, ready in [('PENDING', False), ('INSYNC', True)]:
            self.read.get_change.return_value = {'ChangeInfo': {'Status': status}}
            self.assertEqual(self.m.handler({'action': 'traffic_poll_dns', 'data': self.data}, None)['ready'], ready)

    def external_answers(self, ipv6):
        self.read.get_paginator.return_value.paginate.return_value = [{'ResourceRecordSets': [self.m.desired(IP)]}]
        answers = [{'Status': 0, 'Answer': [{'type': 1, 'data': IP}]}, {'Status': 0, 'Answer': [{'type': 28, 'data': ip} for ip in ipv6]}]
        responses = []
        for value in answers:
            response = MagicMock()
            response.__enter__.return_value.read.return_value = json.dumps(value).encode()
            responses.append(response)
        return responses

    def test_external_check_uses_public_dns_and_pinned_https_without_runtime_dns(self):
        with patch.object(self.m.urllib.request, 'urlopen', side_effect=self.external_answers([])), patch.object(self.m.socket, 'getaddrinfo', side_effect=AssertionError('실행 환경 DNS 조회 금지')):
            result = self.m.external_check(self.data)
        self.assertTrue(result['ready'])
        self.assertFalse(result['api_write_tested'])
        self.assertNotIn('runtime_dns', result)
        self.m.https_checks.assert_called_once_with(IP)

    def test_stale_aaaa_prevents_success(self):
        with patch.object(self.m.urllib.request, 'urlopen', side_effect=self.external_answers(['2001:db8::1'])):
            result = self.m.external_check(self.data)
        self.assertFalse(result['ready'])
        self.m.https_checks.assert_not_called()

    def gateway(self, health, headers=None):
        azure = MagicMock()
        azure.gateway_or_none.return_value = {'properties': {'provisioningState': 'Succeeded'}}
        azure.public_ip_resource.return_value = {'properties': {'ipAddress': IP}}
        azure.gateway = '/gateway'
        azure.call.return_value = (health, headers or {})
        module = types.ModuleType('lambda_function')
        module.Azure = Mock(return_value=azure)
        module.NETWORK_API = '2025-01-01'
        module.verify_gateway = Mock()
        return azure, module

    def test_backend_health_uses_original_client_and_waits_for_async_result(self):
        azure, module = self.gateway({}, {'Location': 'https://management.azure.com/health-operation'})
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP})
        self.assertFalse(result['ready'])
        self.assertEqual(result['operation_url'], 'https://management.azure.com/health-operation')
        module.verify_gateway.assert_called_once()
        self.m.https_checks.assert_not_called()

    def test_unhealthy_backend_does_not_pass(self):
        azure, module = self.gateway({'backendAddressPools': [{'backendHttpSettingsCollection': [{'servers': [{'address': '10.30.0.4', 'health': 'Unhealthy'}]}]}]})
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP})
        self.assertFalse(result['ready'])
        self.m.https_checks.assert_not_called()

    def test_null_backend_health_preserves_async_location(self):
        url = 'https://management.azure.com/health-operation'
        azure, module = self.gateway(None, {'Location': url})
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP})
        self.assertFalse(result['ready'])
        self.assertEqual(result['operation_url'], url)
        self.m.https_checks.assert_not_called()
        self.write.change_resource_record_sets.assert_not_called()

    def test_null_poll_keeps_existing_operation_without_starting_new_query(self):
        url = 'https://management.azure.com/health-operation'
        azure, module = self.gateway(None)
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP, 'operation_url': url})
        azure.call.assert_called_once_with('GET', url)
        self.assertFalse(result['ready'])
        self.assertEqual(result['operation_url'], url)
        self.m.https_checks.assert_not_called()

    def test_null_without_operation_and_invalid_body_never_pass(self):
        azure, module = self.gateway(None)
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP})
        self.assertFalse(result['ready'])
        self.assertIsNone(result['operation_url'])
        azure.call.return_value = ([], {})
        with patch.dict(sys.modules, {'lambda_function': module}), self.assertRaises(ValueError):
            self.m.gateway_check({'expected_ip': IP})
        self.m.https_checks.assert_not_called()
        self.write.change_resource_record_sets.assert_not_called()

    def test_healthy_backend_then_https_reads(self):
        azure, module = self.gateway({'backendAddressPools': [{'backendHttpSettingsCollection': [{'servers': [{'address': '10.30.0.4', 'health': 'Healthy'}]}]}]})
        with patch.dict(sys.modules, {'lambda_function': module}):
            result = self.m.gateway_check({'expected_ip': IP})
        self.assertTrue(result['ready'])
        self.m.https_checks.assert_called_once_with(IP)


class HttpsReadTests(unittest.TestCase):
    def test_pdf_paths_use_get_with_domain_host_and_validate_bodies(self):
        module, _, _, _ = load_traffic()
        connections = []
        for body in (b'<html>ok</html>', b'{"status":"UP"}', b'[{"id":1}]'):
            connection = MagicMock()
            connection.getresponse.return_value.status = 200
            connection.getresponse.return_value.read.return_value = body
            connection.sock.getpeername.return_value = (IP, 443)
            connections.append(connection)
        module.PinnedHTTPS = Mock(side_effect=connections)
        result = module.https_checks(IP)
        for connection, path in zip(connections, ('/petclinic/', '/readyz', '/petclinic/api/vets')):
            connection.request.assert_called_once_with('GET', path, headers={'Host': DOMAIN})
            connection.close.assert_called_once()
        self.assertEqual(set(result), {'web', 'readiness', 'api_read'})


if __name__ == '__main__':
    unittest.main()
