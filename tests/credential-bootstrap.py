"""Exercise the rendered bootstrap script without accessing a Kubernetes cluster."""
import base64
import importlib.util
import os
import sys
import unittest
from unittest.mock import patch

SCRIPT = sys.argv.pop(1)
ENV = {
    "POD_NAMESPACE": "tenant-test",
    "POD_UID": "test-pod",
    "SERVICE_ACCOUNT": "test-client",
    "CLIENT_SECRET": "test-client",
    "CREDENTIAL_NAME": "postgres-test.test",
    "KUBERNETES_SERVICE_HOST": "127.0.0.1",
    "KUBERNETES_SERVICE_PORT_HTTPS": "443",
}
with patch.dict(os.environ, ENV), patch("ssl.create_default_context"):
    spec = importlib.util.spec_from_file_location("bootstrap", SCRIPT)
    bootstrap = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bootstrap)


class BootstrapTests(unittest.TestCase):
    def test_existing_secret_is_not_rotated(self):
        with patch.object(bootstrap, "call", return_value={"data": {"password": "already-set"}}) as api:
            bootstrap.main()
            api.assert_called_once_with(bootstrap.SECRET_PATH)

    def test_mints_only_unissued_account_with_version_precondition(self):
        secret = {"metadata": {"resourceVersion": "1"}}
        locked = {"metadata": {"resourceVersion": "2"}}
        credential = {"metadata": {"resourceVersion": "4"}, "status": {"password": {"origin": "NotIssued"}}}
        issued = {"status": {"username": "test", "password": "synthetic-password"}}
        with patch.object(bootstrap, "call", side_effect=[secret, credential, locked, credential, issued, {}]) as api:
            bootstrap.main()
            request = api.call_args_list[4].args
            self.assertEqual(request[0], bootstrap.CRED_PATH + "/mint")
            self.assertEqual(request[2]["spec"]["preconditions"]["resourceVersion"], "4")
            final_patch = api.call_args_list[5].args[2]
            self.assertEqual(final_patch["metadata"]["resourceVersion"], "2")
            self.assertEqual(base64.b64decode(final_patch["data"]["password"]), b"synthetic-password")
            self.assertIsNone(final_patch["metadata"]["annotations"][bootstrap.LOCK])

    def test_does_not_rotate_existing_external_credentials(self):
        secret = {"metadata": {"resourceVersion": "1"}}
        locked = {"metadata": {"resourceVersion": "2"}}
        for origin in ("Migrated", "Minted", "Revoked"):
            credential = {"metadata": {"resourceVersion": "4"}, "status": {"password": {"origin": origin, "by": "operator"}}}
            with self.subTest(origin=origin), patch.object(bootstrap, "call", side_effect=[secret, credential, locked, credential, {}]) as api:
                with self.assertRaisesRegex(SystemExit, "existingSecret"):
                    bootstrap.main()
                self.assertFalse(any(call.args[0].endswith("/mint") for call in api.call_args_list))

    def test_recovers_lost_mint_only_for_own_identity(self):
        credential = {"status": {"password": {"origin": "Minted", "by": bootstrap.IDENTITY}}}
        self.assertTrue(bootstrap.can_mint(credential))
        credential["status"]["password"]["by"] = "another-operator"
        self.assertFalse(bootstrap.can_mint(credential))


if __name__ == "__main__":
    unittest.main()
