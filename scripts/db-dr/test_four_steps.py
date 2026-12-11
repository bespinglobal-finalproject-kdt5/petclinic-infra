"""실제 SG·DB를 변경하지 않고 우회 경로·순서·데이터 불일치 처리를 검증한다."""
import copy
import importlib.util
import json
import tempfile
from pathlib import Path
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import _steps as steps
from test_db_dr import snapshots


DB_SG = 'sg-11111111111111111'
WRITER_SGS = {'sg-22222222222222222', 'sg-33333333333333333'}
TARGETS = {'account_id': steps.ACCOUNT, 'region': 'ap-northeast-2',
           'rds_security_group_id': DB_SG, 'eks_security_group_id': sorted(WRITER_SGS)[0],
           'proxy_security_group_id': sorted(WRITER_SGS)[1]}


def rules():
    return [dict(SecurityGroupRuleId='sgr-' + str(index), IsEgress=False,
                 IpProtocol='tcp', FromPort=5432, ToPort=5432,
                 ReferencedGroupInfo={'GroupId': group})
            for index, group in enumerate(sorted(WRITER_SGS))] + [
        dict(SecurityGroupRuleId='sgr-admin', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.20.0.18/32'),
        dict(SecurityGroupRuleId='sgr-repl', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.30.0.32/27'),
        dict(SecurityGroupRuleId='sgr-vm', IsEgress=False, IpProtocol='tcp',
             FromPort=5432, ToPort=5432, CidrIpv4='10.30.0.4/32')]


def cloud_for(items):
    cloud = Mock()
    cloud.network_targets.return_value = dict(TARGETS)
    cloud.aws.side_effect = [
        {'DBInstances': [{'VpcSecurityGroups': [{'VpcSecurityGroupId': DB_SG}]}]},
        {'SecurityGroupRules': items}]
    return cloud


class FourSteps(unittest.TestCase):
    def test_rebuilt_security_groups_are_used_for_revoke_and_verification(self):
        cloud = cloud_for(rules())
        inbound = rules()
        cloud.aws.side_effect = [
            {'DBInstances': [{'VpcSecurityGroups': [{'VpcSecurityGroupId': DB_SG}]}]},
            {'SecurityGroupRules': inbound}, {},
            {'DBInstances': [{'VpcSecurityGroups': [{'VpcSecurityGroupId': DB_SG}]}]},
            {'SecurityGroupRules': [r for r in inbound if 'CidrIpv4' in r]}]
        cloud.source_action.return_value = snapshots()[0]
        with tempfile.TemporaryDirectory() as folder:
            result = steps.fence_network(cloud, SimpleNamespace(folder=Path(folder)))
        revoke = cloud.aws.call_args_list[2].args
        self.assertEqual(revoke[:4], ('ec2', 'revoke-security-group-ingress', '--group-id', DB_SG))
        self.assertEqual(set(revoke[5:]), {'sgr-0', 'sgr-1'})
        self.assertEqual(result['network']['business_rules'], [])

    def test_stale_rds_output_blocks_before_revoke(self):
        cloud = cloud_for(rules())
        cloud.network_targets.return_value['rds_security_group_id'] = 'sg-44444444444444444'
        with self.assertRaisesRegex(steps.Blocked, 'RDS'):
            steps.network(cloud)
        self.assertEqual(cloud.aws.call_count, 1)

    def test_stale_writer_output_is_not_treated_as_fenced(self):
        cloud = cloud_for(rules())
        cloud.network_targets.return_value['eks_security_group_id'] = 'sg-44444444444444444'
        with self.assertRaisesRegex(steps.Blocked, '인바운드'):
            steps.assert_network_fenced(cloud)

    def test_output_loading_uses_selected_backend_profile(self):
        cloud = steps.StepCloud(SimpleNamespace(terraform='terraform', terraform_dir=steps.TERRAFORM_DIR,
                                                profile='test-profile'))
        with patch.object(steps.subprocess, 'run', return_value=SimpleNamespace(
                returncode=0, stdout=json.dumps(TARGETS))) as run:
            self.assertEqual(cloud.network_targets(), TARGETS)
            self.assertEqual(run.call_args.kwargs['env']['AWS_PROFILE'], 'test-profile')
            self.assertEqual(run.call_args.args[0][-3:], ['output', '-json', 'db_dr_network'])

    def test_missing_invalid_or_wrong_environment_output_blocks(self):
        invalid = [{}, dict(TARGETS, account_id='000000000000'), dict(TARGETS, region='us-east-1'),
                   dict(TARGETS, rds_security_group_id=''),
                   dict(TARGETS, eks_security_group_id=DB_SG)]
        for output in invalid:
            with self.subTest(output=output):
                cloud = steps.StepCloud(SimpleNamespace(terraform='terraform', terraform_dir=steps.TERRAFORM_DIR,
                                                        profile='test-profile'))
                with patch.object(steps.subprocess, 'run', return_value=SimpleNamespace(
                        returncode=0, stdout=json.dumps(output))):
                    with self.assertRaises(steps.Blocked):
                        cloud.network_targets()
        cloud = steps.StepCloud(SimpleNamespace(terraform='terraform', terraform_dir=steps.TERRAFORM_DIR,
                                                profile='test-profile'))
        with patch.object(steps.subprocess, 'run', return_value=SimpleNamespace(returncode=1)):
            with self.assertRaisesRegex(steps.Blocked, '출력 조회 실패'):
                cloud.network_targets()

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
