"""SSM 의존성 제거·비밀값 전달·관리자 보호를 검증한다."""
import ast
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import db_dr
from _steps import StepCloud


class VpnTransport(unittest.TestCase):
    def args(self, root):
        key, known = root/'key.pem', root/'known_hosts'
        key.write_text('fake-private-key')
        known.write_text('fake-verified-host')
        return SimpleNamespace(ssh_key=key, ssh_known_hosts=known, events=[],
                               aws_db_user='petclinic', aws_db_secret=None)

    def test_password_only_crosses_ssh_stdin_not_argv_or_remote_files(self):
        with tempfile.TemporaryDirectory() as directory:
            args = self.args(Path(directory))
            cloud = db_dr.Cloud(args)
            cloud._source_credentials = {'username':'petclinic', 'password':'test-secret-not-for-argv'}
            def ssh(argv, **options):
                self.assertEqual(argv[0], 'ssh')
                self.assertNotIn('test-secret-not-for-argv', ' '.join(argv))
                self.assertIn('StrictHostKeyChecking=yes', argv)
                self.assertEqual(json.loads(options['input'])['config']['_aws_credential']['password'],
                                 'test-secret-not-for-argv')
                private_key = Path(argv[argv.index('-i')+1])
                self.assertEqual(private_key.stat().st_mode & 0o777, 0o600)
                return subprocess.CompletedProcess(argv, 0, '{"side":"aws"}', '')
            with patch.object(cloud,'az',return_value='72.155.88.201'), \
                 patch.object(cloud,'aws',side_effect=AssertionError('SSM 호출 금지')), \
                 patch.object(db_dr.subprocess,'run',side_effect=ssh):
                self.assertEqual(cloud.source()['side'], 'aws')
            self.assertNotIn('test-secret', json.dumps(args.events))
            self.assertEqual(args.ssh_key.read_text(), 'fake-private-key')

    def test_existing_secret_is_read_without_ssm(self):
        with tempfile.TemporaryDirectory() as directory:
            args = self.args(Path(directory))
            args.aws_db_secret = 'existing-secret'
            cloud = db_dr.Cloud(args)
            with patch.object(cloud, 'aws', return_value={'SecretString':json.dumps(
                    {'username':'petclinic_app','password':'test-only'})}) as aws:
                self.assertEqual(cloud.source_credentials()['username'],'petclinic_app')
                self.assertEqual(aws.call_args.args[0], 'secretsmanager')

    def test_step_action_is_forwarded_to_azure_vm_ssh(self):
        cloud = StepCloud(SimpleNamespace())
        with patch.object(cloud, 'source', return_value={}) as source:
            cloud.source_action('terminate-business')
            source.assert_called_once_with(action='terminate-business')

    def test_remote_source_auth_has_no_kubernetes_dependency(self):
        path = Path(__file__).with_name('remote.py')
        module = ast.parse(path.read_text())
        fn = next(n for n in module.body if isinstance(n,ast.FunctionDef) and n.name=='source_auth')
        scope = {'CONFIG':{'_aws_credential':{'username':'petclinic','password':'test-only'}}}
        exec(compile(ast.Module(body=[fn], type_ignores=[]),str(path),'exec'),scope)
        self.assertEqual(scope['source_auth'](),('petclinic','test-only',None))
        self.assertNotIn('_aws_credential', scope['CONFIG'])

    def test_app_account_cannot_revoke_network_rule(self):
        path = Path(__file__).with_name('aws_write_fence.py')
        spec = importlib.util.spec_from_file_location('fence_step', path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        from unittest.mock import Mock
        cloud=Mock()
        cloud.source_action.return_value={'identity':{'user':'petclinic_app'}}
        with patch.object(module,'fence_network') as fence:
            with self.assertRaises(db_dr.Blocked):
                module.run(cloud,SimpleNamespace(writers_stopped=True))
            fence.assert_not_called()


if __name__ == '__main__':
    unittest.main()
