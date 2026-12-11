"""실제 SG·DB를 변경하지 않고 우회 경로·순서·데이터 불일치 처리를 검증한다."""
import copy
import importlib.util
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import _steps as steps
from test_db_dr import snapshots


def rules():
    return [dict(SecurityGroupRuleId='sgr-' + str(index), IsEgress=False,
                 IpProtocol='tcp', FromPort=5432, ToPort=5432,
                 ReferencedGroupInfo={'GroupId': group})
            for index, group in enumerate(sorted(steps.BLOCKED_SGS))] + [
        dict(SecurityGroupRuleId='sgr-admin', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.20.0.18/32'),
        dict(SecurityGroupRuleId='sgr-repl', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.30.0.32/27'),
        dict(SecurityGroupRuleId='sgr-vm', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.30.0.4/32')]


def cloud_for(items):
    cloud = Mock()
    cloud.aws.side_effect = [
        {'DBInstances': [{'VpcSecurityGroups': [{'VpcSecurityGroupId': steps.DB_SG}]}]},
        {'SecurityGroupRules': items}]
    return cloud


class FourSteps(unittest.TestCase):
    def test_existing_admin_and_replication_rules_are_preserved(self):
        actual = steps.network(cloud_for(rules()))
        self.assertEqual(len(actual['business_rules']), 2)
        self.assertEqual({r['CidrIpv4'] for r in actual['rules'] if 'CidrIpv4' in r},
                         {'10.20.0.18/32', '10.30.0.32/27', '10.30.0.4/32'})

    def test_new_open_route_blocks_before_any_revoke(self):
        items = rules() + [dict(IsEgress=False, IpProtocol='tcp', FromPort=5432,
                               ToPort=5432, CidrIpv4='0.0.0.0/0')]
        with self.assertRaisesRegex(steps.Blocked, '인바운드'):
            steps.network(cloud_for(items))

    def test_open_eks_or_proxy_route_is_not_fenced(self):
        with self.assertRaisesRegex(steps.Blocked, '진입'):
            steps.assert_network_fenced(cloud_for(rules()))

    def test_missing_replication_network_is_not_accepted(self):
        with self.assertRaisesRegex(steps.Blocked, '복제'):
            steps.network(cloud_for([r for r in rules() if r.get('CidrIpv4') != '10.30.0.32/27']))

    def test_missing_azure_vm_route_is_not_accepted(self):
        with self.assertRaisesRegex(steps.Blocked, 'Azure VM'):
            steps.network(cloud_for(rules()[:-1]))

    def test_same_count_changed_row_blocks_compare(self):
        aws, azure = snapshots()
        azure['tables']['owners']['sha256'] = 'changed'
        cloud = Mock()
        cloud.source_action.return_value = aws
        cloud.target.return_value = azure
        with patch.object(steps, 'assert_network_fenced'):
            with self.assertRaisesRegex(steps.Blocked, 'owners'):
                steps.compare(cloud)

    def test_restarted_was_without_db_sessions_is_allowed_with_network_fence(self):
        aws, azure = snapshots()
        aws['workloads']['was-blue'] = {'desired': 2, 'ready': 2}
        cloud = Mock()
        cloud.source_action.return_value = aws
        cloud.target.return_value = azure
        with patch.object(steps, 'assert_network_fenced'):
            result = steps.compare(cloud)
        self.assertFalse(result['final_commit_lsn_proven'])

    def test_existing_client_session_blocks_even_when_idle(self):
        aws, _ = snapshots()
        aws['client_sessions'] = [{'state': 'idle'}]
        with self.assertRaisesRegex(steps.Blocked, '세션'):
            steps.assert_quiet(aws)

    def test_mutation_needs_preceding_success_report(self):
        args = SimpleNamespace(apply=True)
        spec = importlib.util.spec_from_file_location('disable_step', steps.ROOT / 'disable_subscription.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with patch.object(module, 'previous', side_effect=steps.Blocked('선행 단계 없음')):
            cloud = Mock()
            with self.assertRaises(steps.Blocked):
                module.run(cloud, args)
            cloud.target.assert_not_called()


if __name__ == '__main__':
    unittest.main()
