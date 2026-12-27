import json
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

from check_version import ROOT, version_at
from prepare_macos_release import BUNDLE_FILES, BUNDLE_ID, DMG_NAME, SOURCE_FILES, developer_team, main, require_accepted, sign_candidate

FAKE_IDENTITY = "Developer ID Application: Test Only (TESTTEAM00)"


class SigningTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / "build/DieCloud.app"
        for name in (*SOURCE_FILES.values(), "README.md", "CHANGELOG.md", "windows/DieCloud.csproj", "windows/app.manifest"):
            out = self.root / name
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, out)
        for name in BUNDLE_FILES:
            file = self.app / name
            file.parent.mkdir(parents=True, exist_ok=True)
            if name in SOURCE_FILES:
                shutil.copyfile(self.root / SOURCE_FILES[name], file)
            else:
                file.write_bytes(b"mock test file")
        self.calls = []
        self.tag = f"v{version_at(self.root)}"

    def fake_tool(self, operation, tool, *args):
        self.calls.append((operation, tool, args))
        if tool == "ditto":
            self.assertEqual(args[:2], ("--noextattr", "--norsrc"))
            shutil.copytree(*args[2:])
        elif tool == "hdiutil" and args[0] == "create":
            Path(args[-1]).write_bytes(b"mock image")
        elif tool == "codesign" and args[0] == "--display":
            return "Timestamp=Test time\nCodeDirectory v=20500 flags=0x10000(runtime) hashes=0\n"
        return ""

    def test_plan_never_runs_signing(self):
        with patch.object(sys, "argv", ["prepare_macos_release.py"]), \
             patch("prepare_macos_release.sign_candidate", side_effect=AssertionError("signing on default path")), \
             redirect_stdout(StringIO()) as printed:
            self.assertEqual(main(), 0)
            self.assertIn("Plan only", printed.getvalue())

    def test_signs_inside_out_and_only_creates_unique_outputs(self):
        first = sign_candidate(self.root, self.tag, FAKE_IDENTITY, self.fake_tool)
        signs = [args for _, tool, args in self.calls if tool == "codesign" and "--sign" in args]
        self.assertEqual([Path(args[-1]).name for args in signs], ["xray-arm64", "xray-x86_64", "DieCloud.app", DMG_NAME])
        for args in signs[:-1]:
            self.assertIn("--timestamp", args)
            self.assertIn("runtime", args)
            self.assertNotIn("--deep", args)
        requirement_calls = [args for _, tool, args in self.calls if tool == "codesign" and "-R" in args]
        self.assertTrue(any('identifier "' + BUNDLE_ID + '.distribution-dmg"' in arg for args in requirement_calls for arg in args))
        self.assertEqual({args[-1] for _, tool, args in self.calls if tool == "lipo"}, {"arm64", "x86_64"})
        self.assertEqual({tool for _, tool, _ in self.calls}, {"codesign", "ditto", "hdiutil", "lipo"})
        self.assertEqual((self.app / "Contents/MacOS/DieCloud").read_bytes(), b"mock test file")
        self.assertFalse((self.root / "build" / DMG_NAME).exists())
        second = sign_candidate(self.root, self.tag, FAKE_IDENTITY, self.fake_tool)
        self.assertNotEqual(first.parent, second.parent)
        self.assertEqual(first.read_bytes(), b"mock image")

    def test_failure_leaves_no_output(self):
        def missing_timestamp(op, tool, *args):
            if tool == "codesign" and args[0] == "--display":
                return "CodeDirectory flags=0x10000(runtime)\n"
            return self.fake_tool(op, tool, *args)
        with self.assertRaisesRegex(ValueError, "Missing secure timestamp"):
            sign_candidate(self.root, self.tag, FAKE_IDENTITY, missing_timestamp)
        self.assertEqual(list((self.root / "build").iterdir()), [self.app])

    def test_missing_hardened_runtime_stops_before_packaging(self):
        def missing_runtime(op, tool, *args):
            if tool == "codesign" and args[0] == "--display":
                return "Timestamp=Test time\nCodeDirectory flags=0x0(none)\n"
            return self.fake_tool(op, tool, *args)
        with self.assertRaisesRegex(ValueError, "Missing hardened runtime"):
            sign_candidate(self.root, self.tag, FAKE_IDENTITY, missing_runtime)
        self.assertEqual(list((self.root / "build").iterdir()), [self.app])

    def test_rejects_symlink_and_mismatched_tag_before_apple_tools(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            sign_candidate(self.root, "v0.0.0", FAKE_IDENTITY, self.fake_tool)
        (self.app / "Contents/Resources/extra").symlink_to("/outside")
        with self.assertRaisesRegex(ValueError, "Unexpected symlink"):
            sign_candidate(self.root, self.tag, FAKE_IDENTITY, self.fake_tool)
        self.assertEqual(self.calls, [])

    def test_rejects_noncanonical_first_launch_film(self):
        packaged = self.app / "Contents/Resources/first-launch.mp4"
        packaged.write_bytes(packaged.read_bytes() + b"mismatch")
        with self.assertRaisesRegex(ValueError, "first-launch.mp4"):
            sign_candidate(self.root, self.tag, FAKE_IDENTITY, self.fake_tool)
        self.assertEqual(self.calls, [])

    def test_rejects_wrong_identity_type(self):
        with self.assertRaisesRegex(ValueError, "Developer ID Application"):
            developer_team("Developer ID Installer: Test Only (TESTTEAM00)")


class NotaryResponseTests(unittest.TestCase):
    def test_accepts_only_an_accepted_report_with_submission_id(self):
        with tempfile.TemporaryDirectory() as temp:
            report = Path(temp) / "response.json"
            report.write_text(json.dumps({"status": "Accepted", "id": "11111111-1111-4111-8111-111111111111"}))
            require_accepted(report)
            for incomplete in ({"status": "Accepted"}, {"status": "Invalid"}, {"status": "In Progress"}):
                report.write_text(json.dumps(incomplete))
                with self.assertRaises(ValueError):
                    require_accepted(report)


if __name__ == "__main__":
    unittest.main()
