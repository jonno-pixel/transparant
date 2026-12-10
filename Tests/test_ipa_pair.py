import importlib.util
import io
import plistlib
from pathlib import Path
import struct
import unittest
import zipfile


SPEC = importlib.util.spec_from_file_location("verify_pair", Path(__file__).parents[1] / "Scripts" / "verify-pair.py")
VERIFY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFY)


def executable(signed, code=b"\xc0\x03\x5f\xd6", sdk=0x1a0200):
    code_offset = 256
    signature_offset = 512
    signature = b"fixture signature envelope" if signed else b""
    linkedit = struct.pack("<II16sQQQQIIII", 0x19, 72, b"__LINKEDIT", 0x100008000,
                          0x4000 if signed else 0x1000, signature_offset - 16,
                          16 + len(signature), 1, 1, 0, 0)
    build_version = struct.pack("<6I", 0x32, 24, 2, 0x110400, sdk, 0)
    load_commands = linkedit + build_version
    if signed:
        load_commands += struct.pack("<4I", 0x1d, 16, signature_offset, len(signature))
    header = struct.pack("<8I", 0xfeedfacf, 0x100000c, 0, 2, 3 if signed else 2, len(load_commands), 0, 0)
    return (header + load_commands).ljust(code_offset, b"\0") + (code.ljust(signature_offset - code_offset, b"\0")) + signature


def ipa(signed, code=None, icon=b"same icon", sdk=0x1a0200, leftover_profile=False, build="9"):
    buffer = io.BytesIO()
    bundle = VERIFY.APP
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr(bundle + "Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "app.turnline.chat", "CFBundleShortVersionString": "1.0", "CFBundleVersion": build,
        }))
        archive.writestr(bundle + "AppIcon.png", icon)
        archive.writestr(bundle + "Turnline", executable(signed, sdk=sdk) if code is None else executable(signed, code, sdk))
        if signed:
            archive.writestr(bundle + "_CodeSignature/CodeResources", b"sealed resources")
            archive.writestr("SwiftSupport/iphoneos/reference", b"export data outside the app")
        if signed or leftover_profile:
            archive.writestr(bundle + "embedded.mobileprovision", b"profile")
    buffer.seek(0)
    return buffer


class IPAPairTests(unittest.TestCase):
    def test_signature_and_profile_can_differ(self):
        VERIFY.verify_pair(ipa(True), ipa(False))

    def test_changed_resource_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "App resource changed"):
            VERIFY.verify_pair(ipa(True), ipa(False, icon=b"changed icon"))

    def test_changed_instruction_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "executable's signature-free payload changed"):
            VERIFY.verify_pair(ipa(True), ipa(False, code=b"\x00\x00\x20\xd4"))

    def test_changed_bundle_build_number_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "App resource changed: Info.plist"):
            VERIFY.verify_pair(ipa(True), ipa(False, build="10"))

    def test_changed_sdk_load_command_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "Executable load commands differ"):
            VERIFY.verify_pair(ipa(True), ipa(False, sdk=0x1a0300))

    def test_profile_in_unsigned_copy_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "file list differs"):
            VERIFY.verify_pair(ipa(True), ipa(False, leftover_profile=True))


if __name__ == "__main__":
    unittest.main()
