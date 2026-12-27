"""Copy notices from the exact NuGet versions in a self-contained Windows publish."""
import argparse
import json
import shutil
from pathlib import Path


def stage(rid: str, assets: Path, publish: Path) -> None:
    lock = json.loads(assets.read_text(encoding="utf-8-sig"))
    config = json.loads((publish / "DieCloud.runtimeconfig.json").read_text(encoding="utf-8-sig"))
    roots = [Path(p) for p in lock["packageFolders"]]
    fw = {row["name"]: row["version"] for row in config["runtimeOptions"]["includedFrameworks"]}
    web = next(p["path"] for k, p in lock["libraries"].items() if k.split("/")[0].lower() == "microsoft.web.webview2")
    core = f"microsoft.netcore.app.runtime.{rid}/{fw['Microsoft.NETCore.App']}"
    wpf = f"microsoft.windowsdesktop.app.runtime.{rid}/{fw['Microsoft.WindowsDesktop.App']}"
    dest = publish / "notices"
    dest.mkdir(exist_ok=True)
    for package, name, output in (
        (core, "LICENSE.TXT", "dotnet-LICENSE.txt"),
        (core, "THIRD-PARTY-NOTICES.TXT", "dotnet-THIRD-PARTY-NOTICES.txt"),
        (wpf, "LICENSE", "windowsdesktop-LICENSE.txt"),
        (web, "LICENSE.txt", "webview2-LICENSE.txt"),
        (web, "NOTICE.txt", "webview2-NOTICE.txt"),
    ):
        src = next((p / package / name for p in roots if (p / package / name).is_file()), None)
        if src is None:
            raise FileNotFoundError(f"Cannot locate {package}/{name}")
        shutil.copyfile(src, dest / output)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("runtime", choices=("win-x64", "win-arm64"))
    cli.add_argument("assets", type=Path)
    cli.add_argument("publish", type=Path)
    args = cli.parse_args()
    stage(args.runtime, args.assets, args.publish)
