"""Optionally sign a verified local DieCloud build. This script never uploads it."""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable
from pathlib import Path
from uuid import UUID
from xml.etree.ElementTree import ParseError

sys.dont_write_bytecode = True
from check_version import ROOT, version_at

BUNDLE_ID = "local.diecloude.native"
DMG_NAME = f"DieCloud-{version_at(ROOT)}-macos-universal.dmg"
TOOLS = {
    "codesign": "/usr/bin/codesign",
    "ditto": "/usr/bin/ditto",
    "hdiutil": "/usr/bin/hdiutil",
    "lipo": "/usr/bin/lipo",
}
HELPERS = ("arm64", "x86_64")
SOURCE_FILES = {
    "Contents/Info.plist": "Info.plist",
    "Contents/Resources/theme-engine.js": "resources/theme-engine.js",
    "Contents/Resources/shell.html": "resources/shell.html",
    "Contents/Resources/first-launch.mp4": "resources/first-launch.mp4",
    "Contents/Resources/Onest-OFL.txt": "ui/fonts/OFL.txt",
    "Contents/Resources/adblock-rules.json": "resources/adblock-rules.json",
    "Contents/Resources/RELEASE_NOTES.md": "RELEASE_NOTES.md",
    "Contents/Resources/THIRD_PARTY_NOTICES.md": "THIRD_PARTY_NOTICES.md",
}
BUNDLE_FILES = {
    *SOURCE_FILES,
    "Contents/MacOS/DieCloud",
    "Contents/Resources/DieCloud.icns",
    "Contents/_CodeSignature/CodeResources",
    *(f"Contents/Resources/xray-{arch}" for arch in HELPERS),
    *(f"Contents/Resources/Xray-LICENSE-{arch}.txt" for arch in HELPERS),
}
BUNDLE_DIRS = {parent.as_posix() for name in BUNDLE_FILES for parent in Path(name).parents if parent != Path(".")}
Runner = Callable[..., str]


def apple_tool(operation: str, tool: str, *args: str) -> str:
    # No shell, PATH lookup, credential discovery or raw tool output in logs.
    env = {key: os.environ[key] for key in ("HOME", "USER", "LOGNAME", "TMPDIR", "DEVELOPER_DIR") if key in os.environ}
    env.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", LC_ALL="C")
    result = subprocess.run(
        [TOOLS[tool], *args], env=env, check=False, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
    )
    if result.returncode:
        raise RuntimeError(f"{operation}: {tool} failed (exit {result.returncode})")
    return result.stdout


def developer_team(identity: str) -> str:
    match = re.fullmatch(r"Developer ID Application: [^\r\n]+ \(([A-Z0-9]{10})\)", identity)
    if not match:
        raise ValueError("Use the full Developer ID Application certificate name, including its Team ID")
    return match[1]


def validate_input(root: Path, app: Path) -> None:
    if not app.is_dir() or app.is_symlink() or app.parent.is_symlink():
        raise ValueError("Build DieCloud.app in this checkout first; symlinked build or app paths are not allowed")
    files, dirs = set(), set()
    for path in app.rglob("*"):
        relative = path.relative_to(app).as_posix()
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink in app: {relative}")
        if path.is_file():
            files.add(relative)
        elif path.is_dir():
            dirs.add(relative)
        else:
            raise ValueError(f"Unexpected special file in app: {relative}")
    if files != BUNDLE_FILES or dirs != BUNDLE_DIRS:
        raise ValueError("Unexpected DieCloud.app layout; rebuild from the reviewed checkout before signing")
    for packaged, source in SOURCE_FILES.items():
        if (app / packaged).read_bytes() != (root / source).read_bytes():
            raise ValueError(f"App content does not match this checkout: {source}")
    film = (app / "Contents/Resources/first-launch.mp4").read_bytes()
    if not 8 <= len(film) <= 12 * 1024 * 1024 or film[4:8] != b"ftyp":
        raise ValueError("Invalid or oversized bundled first-launch film")
    plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if plist.get("CFBundleIdentifier") != BUNDLE_ID or plist.get("CFBundleExecutable") != "DieCloud":
        raise ValueError("Unexpected app identity or executable")


def verify_signature(run: Runner, item: Path, team: str, identifier: str, *, arch: str | None = None) -> None:
    requirement = (
        f'=anchor apple generic and identifier "{identifier}"'
        ' and certificate 1[field.1.2.840.113635.100.6.2.6] exists'
        ' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        f' and certificate leaf[subject.OU] = "{team}"'
    )
    run(f"Verify Developer ID: {item.name}", "codesign", "--verify", "--strict", "-R", requirement, str(item))
    arch_args = ("--arch", arch) if arch else ()
    info = run(f"Inspect signature: {item.name}", "codesign", "--display", "--verbose=4", *arch_args, str(item))
    if not re.search(r"^Timestamp=.+$", info, re.MULTILINE):
        raise ValueError(f"Missing secure timestamp: {item.name}")
    if arch and not re.search(r"^CodeDirectory[^\n]*flags=[^\n]*\bruntime\b", info, re.MULTILINE):
        raise ValueError(f"Missing hardened runtime: {item.name} ({arch})")


def sign_candidate(root: Path, tag: str, identity: str, run: Runner = apple_tool) -> Path:
    """Use an isolated copy. Publish a local output path only after checks pass."""
    team = developer_team(identity)
    version = version_at(root, tag)
    source = root / "build/DieCloud.app"
    validate_input(root, source)
    with tempfile.TemporaryDirectory(prefix=".diecloud-signing-", dir=source.parent) as temp:
        work = Path(temp)
        volume = work / "volume"
        volume.mkdir()
        app = volume / "DieCloud.app"
        run("Copy the reviewed app", "ditto", "--noextattr", "--norsrc", str(source), str(app))
        validate_input(root, app)
        run("Verify the copied test build", "codesign", "--verify", "--deep", "--strict", str(app))

        for arch in HELPERS:
            run(f"Check app architecture {arch}", "lipo", str(app / "Contents/MacOS/DieCloud"), "-verify_arch", arch)
            helper = app / f"Contents/Resources/xray-{arch}"
            run(f"Check helper architecture {arch}", "lipo", str(helper), "-verify_arch", arch)
            helper_id = f"{BUNDLE_ID}.xray-{arch}"
            run(f"Sign helper {arch}", "codesign", "--force", "--sign", identity, "--timestamp",
                "--options", "runtime", "--identifier", helper_id, str(helper))
            verify_signature(run, helper, team, helper_id, arch=arch)

        run("Sign app", "codesign", "--force", "--sign", identity, "--timestamp", "--options", "runtime", str(app))
        run("Verify the signed app and its sealed contents", "codesign", "--verify", "--deep", "--strict", str(app))
        for arch in HELPERS:
            verify_signature(run, app, team, BUNDLE_ID, arch=arch)

        (volume / "Программы").symlink_to("/Applications", target_is_directory=True)
        image = work / DMG_NAME
        run("Create read-only disk image", "hdiutil", "create", "-volname", "DieCloud",
            "-srcfolder", str(volume), "-format", "UDZO", str(image))
        image_id = f"{BUNDLE_ID}.distribution-dmg"
        run("Sign disk image", "codesign", "--sign", identity, "--timestamp", "--identifier", image_id, str(image))
        verify_signature(run, image, team, image_id)
        run("Verify signed disk image integrity", "hdiutil", "verify", str(image))

        output = Path(tempfile.mkdtemp(prefix=f"DieCloud-{version}-signed-", dir=source.parent)) / DMG_NAME
        return image.rename(output)


def require_accepted(path: Path) -> None:
    report = json.loads(path.read_bytes())
    if not isinstance(report, dict) or report.get("status") != "Accepted":
        raise ValueError("Apple did not report Accepted; do not staple or distribute this candidate")
    try:
        UUID(report["id"])
    except (AttributeError, KeyError, TypeError, ValueError):
        raise ValueError("Notarization response lacks a valid submission ID") from None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sign", action="store_true", help="Sign a copy using Developer ID; uses Apple's timestamp service")
    parser.add_argument("--identity", help="Full Developer ID Application certificate name, not a key or password")
    parser.add_argument("--tag", help="Exact version label required for signing, e.g. v5.1.0")
    parser.add_argument("--check-notary-result", type=Path, metavar="JSON", help="Validate a saved response offline")
    args = parser.parse_args()
    try:
        if args.check_notary_result is not None:
            if args.sign or args.identity is not None or args.tag is not None:
                parser.error("--check-notary-result cannot be combined with signing options")
            require_accepted(args.check_notary_result)
            print("Notarization response: Accepted. Still verify the stapled image and Gatekeeper.")
        elif args.sign:
            if not args.identity or not args.tag:
                parser.error("--sign requires --identity and --tag")
            if sys.platform != "darwin":
                raise RuntimeError("Developer ID signing requires macOS")
            image = sign_candidate(ROOT, args.tag, args.identity)
            print(f"Signed, NOT notarized: {image}")
        else:
            if args.identity is not None or args.tag is not None:
                parser.error("--identity and --tag require explicit --sign")
            print("Plan only. Read docs/macos-distribution.md. No signing, file writes or submission.")
    except (OSError, ValueError, RuntimeError, ParseError) as error:
        print(f"macOS release preparation stopped: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
