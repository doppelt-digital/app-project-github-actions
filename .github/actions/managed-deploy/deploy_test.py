import os
import unittest
from unittest.mock import patch
import deploy


class ManagedDeployTest(unittest.TestCase):
    def test_identity_is_requested_for_exact_project_and_status_is_verified(self):
        endpoint = 'https://api.mainpath.ai/managed-hosting/startplatz/sp-connect/deploy'
        environment = {
            'MAINPATH_DEPLOY_ENDPOINT': endpoint, 'MAINPATH_DEPLOY_ENVIRONMENT': 'dev',
            'MAINPATH_DEPLOY_COMMIT': 'a' * 40, 'MAINPATH_DEPLOY_REPOSITORY': 'sp-connect',
            'ACTIONS_ID_TOKEN_REQUEST_URL': 'https://oidc.example.invalid/token?run=1',
            'ACTIONS_ID_TOKEN_REQUEST_TOKEN': 'request-only',
        }
        with patch.dict(os.environ, environment, clear=True), patch.object(deploy, 'request', side_effect=[
            {'value': 'signed-identity'}, {'deploymentId': 'owned-deployment'}, {'status': 'success'},
        ]) as request:
            deploy.main()
        calls = request.call_args_list
        self.assertIn('audience=https%3A%2F%2Fapi.mainpath.ai%2Fmanaged-hosting%2Fstartplatz%2Fsp-connect%2Fdeploy', calls[0].args[0])
        self.assertEqual((endpoint, 'signed-identity', {'environment': 'dev', 'commit': 'a' * 40, 'repositoryName': 'sp-connect'}), calls[1].args)
        self.assertEqual((endpoint + '/owned-deployment', 'signed-identity'), calls[2].args)

    def test_failed_deployment_cannot_be_reported_as_success(self):
        with patch.dict(os.environ, {
            'MAINPATH_DEPLOY_ENDPOINT': 'https://api.mainpath.ai/managed-hosting/tenant/app/deploy',
            'MAINPATH_DEPLOY_ENVIRONMENT': 'prod', 'MAINPATH_DEPLOY_COMMIT': 'a' * 40,
            'ACTIONS_ID_TOKEN_REQUEST_URL': 'https://oidc.example.invalid/token',
            'ACTIONS_ID_TOKEN_REQUEST_TOKEN': 'request-only',
        }, clear=True), patch.object(deploy, 'request', side_effect=[
            {'value': 'signed-identity'}, {'deploymentId': 'owned'},
            {'status': 'failed', 'failure': {'stage': 'configuration-validation', 'summary': 'Invalid configuration'}},
        ]):
            with self.assertRaisesRegex(SystemExit, 'configuration-validation'):
                deploy.main()


if __name__ == '__main__':
    unittest.main()
