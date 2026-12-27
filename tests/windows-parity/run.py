#!/usr/bin/env python3
"""Exercise DieCloud's production startup decision and serializer with synthetic dependencies."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--repo", type=Path, required=True, help="DieCloud checkout")
parser.add_argument("--dotnet", default="dotnet", help="Path or command for .NET 10 SDK")
args = parser.parse_args()
repo = args.repo.resolve()
evidence = Path(__file__).resolve().parent
main = (repo / "windows/src/App/MainWindow.xaml.cs").read_text(encoding="utf-8")
start = main.index("    private async Task OpenStartupSoundCloudAsync")
stop = main.index("    private readonly TaskCompletionSource _welcomeFinished", start)
gate = main[stop:main.index("    private async Task OpenSoundCloudAsync", stop)]
shell = (repo / "windows/src/App/MainWindow.Shell.cs").read_text(encoding="utf-8")
complete_welcome = shell[shell.index("    private void CompleteWelcome()"):shell.index("    private void TogglePanel(", shell.index("    private void CompleteWelcome()"))]
choice = next(line for line in main.splitlines() if "private enum StartupRouteChoice" in line)
harness = (evidence / "StartupHarness.template").read_text(encoding="utf-8")
harness = harness.replace("/* DIECLOUD_ROUTE_CHOICE */", choice).replace("/* DIECLOUD_ROUTE_METHOD */", main[start:stop])

network = (repo / "windows/src/App/MainWindow.Network.cs").read_text(encoding="utf-8")
retry = network[network.index("    private async Task RetryAsync("):network.index("    private async Task RunVpnCommandAsync(")]
harness = harness.replace("/* DIECLOUD_RETRY_METHOD */", retry)
harness = harness.replace("/* DIECLOUD_UPDATE_GATE */", gate).replace("/* DIECLOUD_COMPLETE_WELCOME */", complete_welcome)

with tempfile.TemporaryDirectory(prefix="diecloud-parity-") as temporary:
    temp = Path(temporary)
    for name in ["Program.cs", "Parity.csproj", "NuGet.Config"]:
        shutil.copyfile(evidence / name, temp / name)
    (temp / "StartupHarness.cs").write_text(harness, encoding="utf-8")
    env = os.environ.copy()
    env.update({
        "DieCloudRepo": str(repo),
        "DOTNET_CLI_HOME": str(temp / "dotnet-home"),
        "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
        "DOTNET_NOLOGO": "1",
        "NUGET_PACKAGES": str(temp / "packages"),
    })
    subprocess.run(
        [args.dotnet, "restore", "Parity.csproj", "--configfile", "NuGet.Config", "-p:NuGetAudit=false"],
        cwd=temp, env=env, check=True,
    )
    subprocess.run([args.dotnet, "run", "--no-restore", "--project", "Parity.csproj"], cwd=temp, env=env, check=True)
