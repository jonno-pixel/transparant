import datetime
import hashlib
import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile


SPEC = importlib.util.spec_from_file_location("prepare_signing", Path(__file__).parents[1] / "Scripts" / "prepare-signing.py")
SIGNING = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SIGNING)


class SavedReleaseTests(unittest.TestCase):
    def test_archive_must_contain_exact_unsigned_app(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            app = root / "Turnline.app"
            app.mkdir()
            (app / "Turnline").write_bytes(b"executable")
            (app / "AppIcon.png").write_bytes(b"icon")
            ipa = root / "unsigned.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                for file in app.iterdir():
                    archive.write(file, "Payload/Turnline.app/" + file.name)
            SIGNING.verify_archived_app(app, ipa)
            (app / "Turnline").write_bytes(b"rebuilt executable")
            with self.assertRaisesRegex(ValueError, "does not match the saved unsigned IPA"):
                SIGNING.verify_archived_app(app, ipa)

    def test_profile_selection_uses_the_bundle_and_distribution_certificate(self):
        identifier = "app.turnline.chat"
        cert = b"fixture DER certificate"
        digest = hashlib.sha1(cert).hexdigest().upper()
        profile = {
            "Name": "Turnline Store",
            "UUID": "fixture-uuid",
            "TeamIdentifier": ["TEAM"],
            "ExpirationDate": datetime.datetime(2099, 1, 1),
            "Entitlements": {"application-identifier": "TEAM." + identifier, "get-task-allow": False},
            "DeveloperCertificates": [cert],
        }
        path = Path("test.mobileprovision")
        identities = [(digest, "Apple Distribution: Example (TEAM)")]
        with patch.object(SIGNING.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, plistlib.dumps(profile))):
            found = SIGNING.select_profile(identifier, "TEAM", "fixture-uuid", [path], identities)
            self.assertEqual(found[2], identities[0])
            with self.assertRaisesRegex(ValueError, "No installed App Store profile"):
                SIGNING.select_profile("app.other", "TEAM", "fixture-uuid", [path], identities)
        profile["ProvisionedDevices"] = ["fixture device"]
        with patch.object(SIGNING.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, plistlib.dumps(profile))):
            with self.assertRaisesRegex(ValueError, "No installed App Store profile"):
                SIGNING.select_profile(identifier, "TEAM", "fixture-uuid", [path], identities)


if __name__ == "__main__":
    unittest.main()
