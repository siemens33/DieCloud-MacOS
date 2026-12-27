"""Cross-platform, read-only release metadata preflight. Info.plist is authoritative."""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
from pathlib import Path
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
HEADING = "## DieCloud {version} для macOS и Windows"
VERSION_PATTERN = re.compile(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")
DOCS = ("README.md", "RELEASE_NOTES.md", "CHANGELOG.md")


def display_version(version: str) -> str:
    """Strip only a zero patch component from a validated technical version."""
    major, minor, patch = version.split(".")
    return f"{major}.{minor}" if patch == "0" else version


def version_at(root: Path, tag: str | None = None) -> str:
    with (root / "Info.plist").open("rb") as file:
        metadata = plistlib.load(file)
    version = metadata.get("CFBundleShortVersionString", "")
    if not VERSION_PATTERN.fullmatch(version) or any(int(part) > 65534 for part in version.split(".")):
        raise ValueError("Info.plist: expected a stable major.minor.patch version valid in Windows metadata")
    if not re.fullmatch(r"[1-9][0-9]*", metadata.get("CFBundleVersion", "")):
        raise ValueError("Info.plist: CFBundleVersion must be a positive integer")
    if metadata.get("CFBundleIdentifier") != "local.diecloude.native":
        raise ValueError("Do not change the installed macOS bundle ID")
    if any(metadata.get(key) != "DieCloud" for key in ("CFBundleDisplayName", "CFBundleName", "CFBundleExecutable")):
        raise ValueError("macOS product, bundle and executable must use DieCloud")
    if tag is not None and tag != f"v{version}":
        raise ValueError(f"tag {tag!r} does not match v{version}")

    project = ElementTree.parse(root / "windows/DieCloud.csproj")
    if project.findtext(".//Version") != version:
        raise ValueError(f"windows/DieCloud.csproj: Version must equal {version}")
    for name in ("AssemblyVersion", "FileVersion"):
        if project.findtext(f".//{name}") != "$(Version).0":
            raise ValueError(f"windows/DieCloud.csproj: {name} must derive from Version")

    manifest = ElementTree.parse(root / "windows/app.manifest")
    identity = manifest.getroot().find("{urn:schemas-microsoft-com:asm.v1}assemblyIdentity")
    if identity is None or identity.get("version") != f"{version}.0" or identity.get("name") != "DieCloud.app":
        raise ValueError(f"windows/app.manifest: use DieCloud.app version {version}.0")

    for name in DOCS:
        lines = (root / name).read_text(encoding="utf-8").splitlines()[:3]
        if HEADING.format(version=display_version(version)) not in lines:
            raise ValueError(f"{name}: add {HEADING.format(version=display_version(version))!r} within the first three lines")
    return version


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="Optional exact release tag to verify, e.g. v5.1.0")
    parser.add_argument("--display", action="store_true", help="Print the release label shown in the app")
    args = parser.parse_args()
    try:
        version = version_at(ROOT, args.tag)
        print(display_version(version) if args.display else version)
    except (OSError, ValueError, TypeError, ElementTree.ParseError) as error:
        print(f"Release metadata: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
