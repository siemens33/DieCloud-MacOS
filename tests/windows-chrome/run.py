#!/usr/bin/env python3
"""Exercise current production maximize and work-area methods with fake Win32 inputs."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[2])
parser.add_argument("--dotnet", default="dotnet")
args = parser.parse_args()
test = Path(__file__).resolve().parent
main = (args.repo / "windows/src/App/MainWindow.xaml.cs").read_text(encoding="utf-8")


def method(start: str, next_method: str) -> str:
    lines = main.splitlines()
    begin, = (i for i, line in enumerate(lines) if line.startswith(start))
    end, = (i for i, line in enumerate(lines) if line.startswith(next_method))
    if end <= begin:
        raise ValueError(f"Unexpected source order: {start}")
    return "\n".join(lines[begin:end]).rstrip()


source_methods = "\n\n".join((
    method("    private static Thickness GetWorkAreaInsets(", "    private void ShellContent_SizeChanged(")
    .replace("    private static Thickness", "    public static Thickness", 1),
    method("    private bool TryHandleSnapButton(", "    private bool IsOverMaximizeButton("),
))
template = (test / "Harness.template").read_text(encoding="utf-8")
marker = "/* DIECLOUD_CHROME_METHODS */"
if template.count(marker) != 1:
    raise ValueError("Missing or duplicate method insertion marker")

with tempfile.TemporaryDirectory(prefix="diecloud-chrome-") as directory:
    work = Path(directory)
    for name in ("NuGet.Config", "ChromeContract.csproj", "Program.cs"):
        shutil.copyfile(test / name, work / name)
    (work / "Harness.cs").write_text(template.replace(marker, source_methods), encoding="utf-8")
    env = dict(os.environ, DOTNET_CLI_HOME=str(work / "dotnet-home"),
               DOTNET_CLI_TELEMETRY_OPTOUT="1", DOTNET_NOLOGO="1",
               NUGET_PACKAGES=str(work / "packages"))
    subprocess.run([args.dotnet, "restore", "ChromeContract.csproj",
                    "--configfile", "NuGet.Config", "-p:NuGetAudit=false"],
                   cwd=work, env=env, check=True)
    subprocess.run([args.dotnet, "run", "--project", "ChromeContract.csproj", "--no-restore"],
                   cwd=work, env=env, check=True)
