import plistlib
import shutil
import struct
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from check_version import DOCS, ROOT, display_version, version_at
from release_assets import GROUPS, MACHINE, assemble, verify_portable


def fake_pe(machine: int) -> bytes:
    # Header fixtures only. These files are never executed.
    data = bytearray(64)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 60, 64)
    return bytes(data) + b"PE\x00\x00" + struct.pack("<H", machine)


class MetadataTests(unittest.TestCase):
    def test_display_version_is_not_the_release_tag(self):
        self.assertEqual(display_version("5.1.0"), "5.1")
        self.assertEqual(display_version("5.0.3"), "5.0.3")
        self.assertEqual(version_at(ROOT, "v5.1.0"), "5.1.0")

    def test_version_aligned(self):
        version = version_at(ROOT)
        self.assertEqual(version_at(ROOT, f"v{version}"), version)
        with self.assertRaisesRegex(ValueError, "does not match"):
            version_at(ROOT, f"v{version}-rc.1")

    def test_cannot_change_tracking_identity(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            metadata = plistlib.loads((ROOT / "Info.plist").read_bytes())
            metadata["CFBundleIdentifier"] = "test.not-diecloud"
            (root / "Info.plist").write_bytes(plistlib.dumps(metadata))
            with self.assertRaisesRegex(ValueError, "bundle ID"):
                version_at(root)

    def test_stale_docs_block_preflight(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "windows").mkdir()
            for name in ("Info.plist", "windows/DieCloud.csproj", "windows/app.manifest", *DOCS):
                shutil.copyfile(ROOT / name, root / name)
            (root / "README.md").write_text("## Stale release", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "README.md"):
                version_at(root)


class ArtifactTests(unittest.TestCase):
    def test_portable_architecture_and_engine(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "test.zip"
            with ZipFile(path, "w") as archive:
                for name in ("DieCloud.exe", "coreclr.dll", "xray.exe", "WebView2Loader.dll"):
                    archive.writestr(name, fake_pe(MACHINE["win-arm64"]))
                archive.writestr("DieCloud.dll", b"DieCloud.resources.theme-engine.js\0test")
                for name in (
                    "PresentationFramework.dll",
                    "Microsoft.Web.WebView2.Core.dll",
                    "Microsoft.Web.WebView2.Wpf.dll",
                    "Microsoft.Windows.SDK.NET.dll",
                    "WinRT.Runtime.dll",
                    "resources/theme-engine.js",
                    "resources/adblock-rules.json",
                    "Xray-LICENSE.txt",
                    "THIRD_PARTY_NOTICES.md",
                ):
                    archive.writestr(name, b"test")
            verify_portable("win-arm64", path, b"test")
            with self.assertRaisesRegex(ValueError, "wrong architecture"):
                verify_portable("win-x64", path, b"test")
            with self.assertRaisesRegex(ValueError, "different theme engine"):
                verify_portable("win-arm64", path, b"wrong")

            for missing in ("Microsoft.Windows.SDK.NET.dll", "WinRT.Runtime.dll"):
                incomplete = Path(temp) / f"missing-{missing}.zip"
                with ZipFile(path) as original, ZipFile(incomplete, "w") as candidate:
                    for member in original.infolist():
                        if member.filename != missing:
                            candidate.writestr(member.filename, original.read(member))
                with self.assertRaisesRegex(ValueError, f"missing {missing}"):
                    verify_portable("win-arm64", incomplete, b"test")

    def test_rejects_incomplete_release(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "diecloud-macos").mkdir()
            with self.assertRaisesRegex(ValueError, "Wrong file set"):
                assemble(root, root / "release")
            self.assertFalse((root / "release").exists())

    def test_stage_and_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for group, names in GROUPS.items():
                folder = root / group
                folder.mkdir()
                for name in names:
                    (folder / name).write_bytes(b"data")
            destination = root / "release"
            assemble(root, destination)
            checksums = (destination / "SHA256SUMS.txt").read_text(encoding="ascii").splitlines()
            expected = sorted(name for names in GROUPS.values() for name in names)
            self.assertEqual(expected, [record.split("  ")[1] for record in checksums])
            self.assertTrue(all(record.startswith("3a6eb079") for record in checksums))
            with self.assertRaises(FileExistsError):
                assemble(root, destination)


if __name__ == "__main__":
    unittest.main()
