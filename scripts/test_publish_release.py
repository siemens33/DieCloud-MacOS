"""Offline publication contract; never invokes GitHub or mounts a real volume."""
import argparse
import contextlib
import hashlib
import io
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from publish_release import (
    ReleaseError, checkout_snapshot, create_draft, draft_command, execute, locate_packages, names,
    remote_draft_preflight, remote_tag_commit, repo_from_origin,
    verify_existing_manifest, verify_setup,
)

VERSION = "5.2.0"
TAG = "v" + VERSION
HEAD = "a" * 40
REPO = "siemens33/DieCloud-MacOS"


def fixture_setup(version=(5, 2, 0, 0)):
    # Minimal local PE/VS_FIXEDFILEINFO fixture, not executable code.
    key = "VS_VERSION_INFO\0".encode("utf-16le")
    ms, ls = version[0] << 16 | version[1], version[2] << 16 | version[3]
    block = bytearray(b"\0" * 6 + key)
    block.extend(b"\0" * (-len(block) % 4))
    block.extend(struct.pack("<13I", 0xFEEF04BD, 0x10000, ms, ls, ms, ls, *([0] * 7)))
    struct.pack_into("<HHH", block, 0, len(block), 52, 0)
    dos = bytearray(128)
    dos[:2] = b"MZ"
    struct.pack_into("<I", dos, 60, 128)
    pe = bytearray(24)
    pe[:4] = b"PE\0\0"
    struct.pack_into("<HH", pe, 4, 0x14C, 1)
    struct.pack_into("<H", pe, 20, 224)
    opt = bytearray(224)
    struct.pack_into("<H", opt, 0, 0x10B)
    struct.pack_into("<II", opt, 112, 4096, len(block))
    section = bytearray(40)
    section[:5] = b".rsrc"
    struct.pack_into("<IIII", section, 8, len(block), 4096, len(block), 512)
    data = dos + pe + opt + section
    data.extend(b"\0" * (512 - len(data)))
    return bytes(data + block)


class PublishChecks(unittest.TestCase):
    def test_exact_repository_and_no_embedded_credentials(self):
        for url in (f"https://github.com/{REPO}.git", f"git@github.com:{REPO}.git",
                    f"ssh://git@github.com/{REPO}"):
            self.assertEqual(repo_from_origin(url), REPO)
        for url in ("https://user:secret@github.com/a/b", "https://github.com.evil/a/b",
                    "https://github.com/a/../b", "/tmp/repo"):
            with self.assertRaises(ReleaseError):
                repo_from_origin(url)

    def test_pe_version_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "setup.exe"
            p.write_bytes(fixture_setup())
            verify_setup(p, VERSION)
            p.write_bytes(fixture_setup((5, 1, 0, 0)))
            with self.assertRaisesRegex(ReleaseError, "другую версию"):
                verify_setup(p, VERSION)

    def test_manifest_exact_and_corrupted(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files = [root / n for n in names(VERSION)]
            for p in files:
                p.write_bytes(p.name.encode())
            manifest = root / "SHA256SUMS.txt"
            content = "".join(hashlib.sha256(p.read_bytes()).hexdigest() + "  " + p.name + "\n" for p in files)
            manifest.write_text(content, encoding="ascii")
            verify_existing_manifest(root, files)
            files[0].write_bytes(b"corrupt")
            with self.assertRaisesRegex(ReleaseError, "SHA-256"):
                verify_existing_manifest(root, files)
            manifest.write_text(content + content, encoding="ascii")
            with self.assertRaisesRegex(ReleaseError, "дублированный"):
                verify_existing_manifest(root, files)

    def test_tag_matches_peeled_commit(self):
        annotated = f"{'b'*40}\trefs/tags/{TAG}\n{HEAD}\trefs/tags/{TAG}^{{}}\n"
        self.assertEqual(remote_tag_commit(annotated, TAG), HEAD)
        self.assertEqual(remote_tag_commit(f"{HEAD}\trefs/tags/{TAG}\n", TAG), HEAD)
        with self.assertRaises(ReleaseError):
            remote_tag_commit("", TAG)

    def test_duplicate_release_fails_before_creation(self):
        values = [HEAD, f"{HEAD}\trefs/tags/{TAG}\n", "", TAG + "\n"]
        with patch("publish_release.run", side_effect=values) as mock:
            with self.assertRaisesRegex(ReleaseError, "уже существует"):
                remote_draft_preflight(Path("/unused"), REPO, TAG, HEAD)
        self.assertEqual(mock.call_count, 4)
        self.assertTrue(all(call.args[0][:3] != ["gh", "release", "create"] for call in mock.call_args_list))

    def test_missing_local_tag_stops_before_network(self):
        with patch("publish_release.run", side_effect=ReleaseError("mock missing tag")) as mock:
            with self.assertRaisesRegex(ReleaseError, "Локальный тег v5.2.0 не найден"):
                remote_draft_preflight(Path("/unused"), REPO, TAG, HEAD)
        self.assertEqual(mock.call_count, 1)

    def test_only_draft_uses_exact_five_assets_and_existing_tag(self):
        files = [Path("/verified") / n for n in names(VERSION)]
        command = draft_command(REPO, TAG, files, Path("/verified/SHA256SUMS.txt"), Path("/notes"))
        self.assertEqual(command[:4], ["gh", "release", "create", TAG])
        self.assertEqual(command[4:9], list(map(str, files)))
        self.assertIn("--draft", command)
        self.assertIn("--prerelease", command)
        self.assertIn("--verify-tag", command)
        self.assertNotIn("--clobber", command)

    def test_default_and_stage_make_no_network_calls(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files = [root / n for n in names(VERSION)]
            for p in files:
                p.write_bytes(p.name.encode())
            (root / "RELEASE_NOTES.md").write_text("Fixture", encoding="utf-8")
            def local_run(args, *unused, **kw):
                if args[:2] == ["git", "rev-parse"]:
                    return HEAD
                if args[:2] == ["git", "status"]:
                    return ""
                raise AssertionError(f"Unexpected external command: {args}")
            with patch("publish_release.version_at", return_value=VERSION),                  patch("publish_release.configured_repo", return_value=REPO),                  patch("publish_release.package_paths", return_value=files),                  patch("publish_release.run", side_effect=local_run),                  patch("publish_release.verify_packages", side_effect=lambda r, folder, v, t: [folder / p.name for p in files]),                  contextlib.redirect_stdout(io.StringIO()):
                execute(root, argparse.Namespace(draft=False, stage=False, confirm_tag=None, assets_dir=None))
                self.assertFalse((root / "build").exists())
                execute(root, argparse.Namespace(draft=False, stage=True, confirm_tag=None, assets_dir=None))
                stages = list((root / "build").glob("github-release-v5.2.0-*"))
                self.assertEqual(len(stages), 1)
                verify_existing_manifest(stages[0], [stages[0] / p.name for p in files])
                with self.assertRaisesRegex(ReleaseError, "без .git"):
                    execute(root, argparse.Namespace(draft=True, stage=False, confirm_tag=TAG, assets_dir=None))

    def test_export_packages_folder_is_auto_detected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            flat = root / "packages"
            flat.mkdir()
            for n in names(VERSION):
                (flat / n).write_bytes(b"fixture")
            self.assertEqual(locate_packages(root, VERSION, None), (flat, [flat / n for n in names(VERSION)]))
            self.assertEqual(locate_packages(root, VERSION, flat), (flat, [flat / n for n in names(VERSION)]))
            (flat / names(VERSION)[0]).unlink()
            (flat / "DieCloud-5.1.0-macos-universal.dmg").write_bytes(b"old")
            with self.assertRaisesRegex(ReleaseError, "DieCloud-5.2.0-macos-universal.dmg"):
                locate_packages(root, VERSION, None)

    def test_empty_export_gives_assets_dir_instructions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaisesRegex(ReleaseError, "--assets-dir"):
                locate_packages(root, VERSION, None)

    def test_archive_has_no_checkout_and_does_not_call_git(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch("publish_release.run", side_effect=AssertionError("archive must not call git")):
                self.assertIsNone(checkout_snapshot(root))

    def test_draft_confirmation_required_in_git_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch("publish_release.version_at", return_value=VERSION), \
                 patch("publish_release.configured_repo", return_value=REPO), \
                 patch("publish_release.checkout_snapshot", return_value=(HEAD, False)), \
                 patch("publish_release.expected_repo", side_effect=AssertionError("missing opt-in")), \
                 contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(ReleaseError, "confirm-tag"):
                    execute(root, argparse.Namespace(draft=True, stage=False, confirm_tag=None, assets_dir=None))

    def test_failed_upload_does_not_retry_or_delete(self):
        with patch("publish_release.run", side_effect=ReleaseError("mock interrupted")) as mock:
            with self.assertRaisesRegex(ReleaseError, "вслепую"):
                create_draft(Path("/unused"), REPO, TAG, [Path(n) for n in names(VERSION)], Path("SHA256SUMS.txt"), Path("notes"))
        self.assertEqual(mock.call_count, 1)


if __name__ == "__main__":
    unittest.main()
