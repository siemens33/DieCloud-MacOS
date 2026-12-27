"""Stage pinned notices and helper; create and verify one self-contained DieCloud ZIP.

Called by Windows build.ps1 and by cross-build verification. Supply a *fresh*
dotnet publish directory and the official Xray archive pinned in xray-lock.json.
No installation, Internet or publication: this step consumes local files only.
"""
import argparse
import hashlib
import json
import shutil
import sys
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from stage_windows_notices import stage


def package(runtime: str, folder: Path, helper: Path, output: Path, assets: Path) -> None:
    version = json.loads((folder / "DieCloud.runtimeconfig.json").read_text(encoding="utf-8-sig"))
    if not version.get("runtimeOptions", {}).get("includedFrameworks"):
        raise ValueError("A self-contained dotnet publish directory is required.")
    lock = json.loads((ROOT / "scripts/xray-lock.json").read_text(encoding="utf-8"))
    archive_name = {"win-x64": "Xray-windows-64.zip", "win-arm64": "Xray-windows-arm64-v8a.zip"}[runtime]
    # Hash and consume the same open file. No unverified entry is ever executed.
    with helper.open("rb") as stream:
        digest = hashlib.sha256()
        while block := stream.read(1024 * 1024):
            digest.update(block)
        if digest.hexdigest() != lock["sha256"][archive_name]:
            raise ValueError("SHA-256 mismatch for " + archive_name)
        stream.seek(0)
        with ZipFile(stream) as archive:
            for src, name in (("xray.exe", "xray.exe"), ("LICENSE", "Xray-LICENSE.txt")):
                with archive.open(src) as source, (folder / name).open("wb") as target:
                    shutil.copyfileobj(source, target)
    stage(runtime, assets, folder)
    shutil.copyfile(ROOT / "THIRD_PARTY_NOTICES.md", folder / "THIRD_PARTY_NOTICES.md")
    if output.exists() or output.parent.resolve().is_relative_to(folder.resolve()):
        raise ValueError("Use a new ZIP path outside the publish folder.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        candidate = Path(temp) / "candidate.zip"
        with ZipFile(candidate, "w", ZIP_DEFLATED, compresslevel=6) as archive:
            for file in sorted(folder.rglob("*")):
                if file.is_symlink():
                    raise ValueError("Unexpected symlink in publish folder: " + file.name)
                if file.is_file():
                    archive.write(file, file.relative_to(folder).as_posix())
        # Use the release validator CLI so the exact same version-specific resource
        # and platform checks apply here and to an installer created from a saved ZIP.
        import subprocess
        subprocess.run([sys.executable, str(ROOT / "scripts/release_assets.py"),
                        "verify-portable", runtime, str(candidate)], check=True)
        candidate.replace(output)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("runtime", choices=("win-x64", "win-arm64"))
    cli.add_argument("publish", type=Path)
    cli.add_argument("xray", type=Path)
    cli.add_argument("output", type=Path)
    args = cli.parse_args()
    package(args.runtime, args.publish, args.xray, args.output, ROOT / "windows/obj/project.assets.json")
