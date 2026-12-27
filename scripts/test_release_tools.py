import plistlib
import shutil
import struct
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

from check_version import DOCS, ROOT, display_version, version_at
from release_assets import GROUPS, MACHINE, assemble, digest, verify_portable


def fake_pe(machine: int) -> bytes:
    # Header fixtures only. These files are never executed.
    data = bytearray(64)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 60, 64)
    return bytes(data) + b"PE\x00\x00" + struct.pack("<H", machine)


def make_release_fixture(artifacts: Path, *, stale_shell: bool = False) -> None:
    for group, names in GROUPS.items():
        folder = artifacts / group
        folder.mkdir(parents=True)
        for name in names:
            path = folder / name
            if not name.endswith(".zip"):
                path.write_bytes(b"fixture")
                continue
            runtime = group.removeprefix("diecloud-")
            with ZipFile(path, "w") as archive:
                for binary in ("DieCloud.exe", "coreclr.dll", "xray.exe", "WebView2Loader.dll"):
                    archive.writestr(binary, fake_pe(MACHINE[runtime]))
                assembly = bytearray()
                for asset in ("theme-engine.js", "shell.html", "adblock-rules.json", "first-launch.mp4"):
                    data = (ROOT / "resources" / asset).read_bytes()
                    if stale_shell and asset == "shell.html":
                        data += b"<!-- old UI -->"
                    archive.writestr(f"resources/{asset}", data)
                    assembly.extend(f"DieCloud.resources.{asset}\0".encode("ascii") + data)
                archive.writestr("DieCloud.dll", assembly)
                archive.writestr("notices/Onest-OFL.txt", (ROOT / "ui/fonts/OFL.txt").read_bytes())
                for asset in ("PresentationFramework.dll", "Microsoft.Web.WebView2.Core.dll",
                              "Microsoft.Web.WebView2.Wpf.dll", "Microsoft.Windows.SDK.NET.dll",
                              "WinRT.Runtime.dll", "Xray-LICENSE.txt", "THIRD_PARTY_NOTICES.md",
                              "notices/dotnet-LICENSE.txt", "notices/dotnet-THIRD-PARTY-NOTICES.txt",
                              "notices/windowsdesktop-LICENSE.txt", "notices/webview2-LICENSE.txt",
                              "notices/webview2-NOTICE.txt"):
                    archive.writestr(asset, b"fixture")


class MetadataTests(unittest.TestCase):
    def test_display_version_is_not_the_release_tag(self):
        self.assertEqual(display_version("5.1.0"), "5.1")
        self.assertEqual(display_version("5.0.3"), "5.0.3")
        self.assertEqual(display_version("5.2.0"), "5.2")
        self.assertEqual(display_version("5.2.1"), "5.2.1")
        self.assertEqual(display_version("5.2.2"), "5.2.2")
        self.assertEqual(display_version("5.2.3"), "5.2.3")
        self.assertEqual(display_version("5.2.4"), "5.2.4")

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
                archive.writestr("DieCloud.dll", b"DieCloud.resources.theme-engine.js\0test"
                                 b"DieCloud.resources.shell.html\0shell"
                                 b"DieCloud.resources.adblock-rules.json\0rules"
                                 b"DieCloud.resources.first-launch.mp4\0\x00\x00\x00\x10ftypfixture")
                for name in (
                    "PresentationFramework.dll",
                    "Microsoft.Web.WebView2.Core.dll",
                    "Microsoft.Web.WebView2.Wpf.dll",
                    "Microsoft.Windows.SDK.NET.dll",
                    "WinRT.Runtime.dll",
                    "resources/theme-engine.js",
                    "Xray-LICENSE.txt",
                    "THIRD_PARTY_NOTICES.md",
                    "notices/dotnet-LICENSE.txt",
                    "notices/dotnet-THIRD-PARTY-NOTICES.txt",
                    "notices/windowsdesktop-LICENSE.txt",
                    "notices/webview2-LICENSE.txt",
                    "notices/webview2-NOTICE.txt",
                ):
                    archive.writestr(name, b"test")
                archive.writestr("resources/shell.html", b"shell")
                archive.writestr("resources/adblock-rules.json", b"rules")
                archive.writestr("resources/first-launch.mp4", b"\x00\x00\x00\x10ftypfixture")
                archive.writestr("notices/Onest-OFL.txt", b"font license")
            kwargs = {"shell": b"shell", "adblock": b"rules", "font_license": b"font license",
                      "movie": b"\x00\x00\x00\x10ftypfixture"}
            verify_portable("win-arm64", path, b"test", **kwargs)
            with self.assertRaisesRegex(ValueError, "wrong architecture"):
                verify_portable("win-x64", path, b"test", **kwargs)
            with self.assertRaisesRegex(ValueError, "different theme engine"):
                verify_portable("win-arm64", path, b"wrong", **kwargs)

            with self.assertRaisesRegex(ValueError, "different shared shell"):
                verify_portable("win-arm64", path, b"test", **{**kwargs, "shell": b"stale"})
            with self.assertRaisesRegex(ValueError, "different Onest font license"):
                verify_portable("win-arm64", path, b"test", **{**kwargs, "font_license": b"stale"})

            with self.assertRaisesRegex(ValueError, "different first-launch film"):
                verify_portable("win-arm64", path, b"test", **{**kwargs, "movie": b"\x00\x00\x00\x10ftypstale"})
            with self.assertRaisesRegex(ValueError, "Invalid or oversized bundled first-launch film"):
                verify_portable("win-arm64", path, b"test", **{**kwargs, "movie": b"not a film"})

            for missing in ("Microsoft.Windows.SDK.NET.dll", "WinRT.Runtime.dll", "resources/shell.html", "resources/first-launch.mp4", "notices/Onest-OFL.txt"):
                incomplete = Path(temp) / f"missing-{missing.replace(chr(47), chr(95))}.zip"
                with ZipFile(path) as original, ZipFile(incomplete, "w") as candidate:
                    for member in original.infolist():
                        if member.filename != missing:
                            candidate.writestr(member.filename, original.read(member))
                with self.assertRaisesRegex(ValueError, f"missing {missing}"):
                    verify_portable("win-arm64", incomplete, b"test", **kwargs)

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
            make_release_fixture(root)
            destination = root / "release"
            assemble(root, destination)
            checksums = (destination / "SHA256SUMS.txt").read_text(encoding="ascii").splitlines()
            expected = sorted(name for names in GROUPS.values() for name in names)
            self.assertEqual(expected, [record.split("  ")[1] for record in checksums])
            self.assertEqual(checksums, [f"{digest(destination / name)}  {name}" for name in expected])
            with self.assertRaises(FileExistsError):
                assemble(root, destination)


    def test_stage_rejects_correctly_named_but_stale_shared_shell(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            make_release_fixture(root, stale_shell=True)
            out = root / "release"
            with self.assertRaisesRegex(ValueError, "different shared shell"):
                assemble(root, out)
            self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main()
