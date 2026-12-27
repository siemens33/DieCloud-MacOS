"""Validate packages offline and stage a deterministic release asset set."""

from __future__ import annotations

import argparse
import hashlib
import shutil
import struct
import stat
import sys
from pathlib import Path, PurePosixPath
from typing import BinaryIO
from zipfile import BadZipFile, ZipFile

from check_version import version_at

ROOT = Path(__file__).resolve().parents[1]
MACHINE = {"win-x64": 0x8664, "win-arm64": 0xAA64}
RESERVED_WINDOWS_NAMES = {"con", "prn", "aux", "nul", *(f"com{i}" for i in range(1, 10)),
                          *(f"lpt{i}" for i in range(1, 10))}
VERSION = version_at(ROOT)
MACOS_NAME = f"DieCloud-{VERSION}-macos-universal.dmg"
GROUPS = {
    "diecloud-macos": (MACOS_NAME,),
    **{
        f"diecloud-{rid}": (f"DieCloud-{VERSION}-Setup-{rid[4:]}.exe",
                           f"DieCloud-{VERSION}-windows-{rid[4:]}.zip")
        for rid in MACHINE
    }
}


def require_package(path: Path) -> None:
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError(f"Missing or empty package: {path}")


def pe_machine(stream: BinaryIO) -> int:
    dos = stream.read(64)
    if len(dos) != 64 or dos[:2] != b"MZ":
        raise ValueError("Missing DOS header")
    offset = struct.unpack_from("<I", dos, 60)[0]
    if not 64 <= offset <= 1024 * 1024:
        raise ValueError("Invalid PE offset")
    stream.seek(offset)
    header = stream.read(6)
    if len(header) != 6 or header[:4] != b"PE\x00\x00":
        raise ValueError("Missing PE header")
    return struct.unpack_from("<H", header, 4)[0]


def verify_portable(runtime: str, path: Path, engine: bytes, *,
                    shell: bytes | None = None, adblock: bytes | None = None,
                    font_license: bytes | None = None, movie: bytes | None = None) -> None:
    shell = (ROOT / "resources/shell.html").read_bytes() if shell is None else shell
    adblock = (ROOT / "resources/adblock-rules.json").read_bytes() if adblock is None else adblock
    font_license = (ROOT / "ui/fonts/OFL.txt").read_bytes() if font_license is None else font_license
    movie = (ROOT / "resources/first-launch.mp4").read_bytes() if movie is None else movie
    if not 8 <= len(movie) <= 12 * 1024 * 1024 or movie[4:8] != b"ftyp":
        raise ValueError("Invalid or oversized bundled first-launch film")
    required = {
        "DieCloud.exe",
        "DieCloud.dll",
        "coreclr.dll",
        "PresentationFramework.dll",
        "Microsoft.Web.WebView2.Core.dll",
        "Microsoft.Web.WebView2.Wpf.dll",
        # WPF media session integration uses the Windows SDK projection.
        "Microsoft.Windows.SDK.NET.dll",
        "WinRT.Runtime.dll",
        "resources/theme-engine.js",
        "resources/shell.html",
        "resources/first-launch.mp4",
        "resources/adblock-rules.json",
        "xray.exe",
        "Xray-LICENSE.txt",
        "THIRD_PARTY_NOTICES.md",
        "notices/dotnet-LICENSE.txt",
        "notices/dotnet-THIRD-PARTY-NOTICES.txt",
        "notices/windowsdesktop-LICENSE.txt",
        "notices/webview2-LICENSE.txt",
        "notices/webview2-NOTICE.txt",
        "notices/Onest-OFL.txt",
    }
    require_package(path)
    with ZipFile(path) as archive:
        # Windows file names are case-insensitive. Reject duplicate or unsafe archive paths.
        members = {}
        for info in archive.infolist():
            original = info.filename
            name = PurePosixPath(original)
            if (name.is_absolute() or ".." in name.parts or "\\" in original or ":" in original
                    or name.as_posix() != original.rstrip("/")
                    or any(component.endswith((" ", ".")) or component.split(".")[0].lower() in RESERVED_WINDOWS_NAMES
                           for component in name.parts)
                    or stat.S_ISLNK(info.external_attr >> 16)):
                raise ValueError(f"Unexpected ZIP entry path: {original!r}")
            if info.is_dir():
                continue
            key = name.as_posix().casefold()
            if key in members:
                raise ValueError(f"Duplicate ZIP entry: {original!r}")
            members[key] = info
        for name in sorted(required):
            if (entry := members.get(name.casefold())) is None or not entry.file_size:
                raise ValueError(f"{runtime} portable package missing {name}")
        assembly = archive.read(members["diecloud.dll"])
        for asset, label, expected in (
                ("theme-engine.js", "theme engine", engine), ("shell.html", "shared shell", shell),
                ("adblock-rules.json", "adblock rules", adblock),
                ("first-launch.mp4", "first-launch film", movie)):
            if archive.read(members[f"resources/{asset}"]) != expected:
                raise ValueError(f"{runtime} package contains a different {label}")
            if f"DieCloud.resources.{asset}".encode("ascii") not in assembly or expected not in assembly:
                raise ValueError(f"{runtime} package is missing the canonical embedded {label}")
        if archive.read(members["notices/onest-ofl.txt"]) != font_license:
            raise ValueError(f"{runtime} package contains a different Onest font license")
        candidates = [
            name for name in ("webview2loader.dll", f"runtimes/{runtime}/native/webview2loader.dll")
            if name in members
        ]
        if not candidates:
            raise ValueError(f"{runtime} portable package missing its WebView2 loader")
        for name in ["diecloud.exe", "coreclr.dll", "xray.exe", *candidates]:
            with archive.open(members[name]) as stream:
                if pe_machine(stream) != MACHINE[runtime]:
                    raise ValueError(f"{runtime} package has a binary for the wrong architecture: {name}")
        if invalid := archive.testzip():
            raise ValueError(f"Invalid ZIP CRC: {invalid}")


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        while block := stream.read(1024 * 1024):
            value.update(block)
    return value.hexdigest()


def assemble(artifacts: Path, destination: Path) -> None:
    staged = []
    for group, names in GROUPS.items():
        directory = artifacts / group
        if not directory.is_dir() or directory.is_symlink():
            raise ValueError(f"Missing artifact group {group}")
        if {path.name for path in directory.iterdir()} != set(names):
            raise ValueError(f"Wrong file set in artifact group {group}; expected {', '.join(names)}")
        for name in names:
            source = directory / name
            require_package(source)
            staged.append(source)

    # Cross-check the archived payloads again after CI artifact transport.
    # This rejects a ZIP built from a different branch even when its filename matches.
    engine = (ROOT / "resources/theme-engine.js").read_bytes()
    for runtime in MACHINE:
        group = f"diecloud-{runtime}"
        portable = GROUPS[group][1]
        verify_portable(runtime, artifacts / group / portable, engine)

    # Validate every group before producing output. Never overwrite an existing release set.
    destination.mkdir(parents=True, exist_ok=False)
    records = []
    for source in sorted(staged, key=lambda path: path.name):
        target = destination / source.name
        shutil.copyfile(source, target)
        records.append(f"{digest(target)}  {target.name}\n")
    (destination / "SHA256SUMS.txt").write_text("".join(records), encoding="ascii", newline="\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    portable = commands.add_parser("verify-portable")
    portable.add_argument("runtime", choices=MACHINE)
    portable.add_argument("archive", type=Path)
    assemble_parser = commands.add_parser("assemble")
    assemble_parser.add_argument("artifacts", type=Path)
    assemble_parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "verify-portable":
            verify_portable(args.runtime, args.archive, (ROOT / "resources/theme-engine.js").read_bytes())
        else:
            assemble(args.artifacts, args.destination)
    except (OSError, ValueError, BadZipFile) as error:
        print(f"Package verification: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
