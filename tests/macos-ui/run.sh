#!/bin/bash
# Native AppKit settings-panel smoke; run with bash tests/macos-ui/run.sh [source-root].
set -euo pipefail
ulimit -c 0
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This offline smoke requires native AppKit on macOS." >&2
  exit 1
fi
test_root="$(cd -- "$(dirname -- "$0")" && pwd -P)"
root="${1:-$(cd -- "$test_root/../.." && pwd -P)}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-macos-ui.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
id="org.diecloud.testing.panel.$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
/usr/bin/python3 - "$root" "$scratch" "$id" <<'PY'
import plistlib
import re
import sys
from pathlib import Path

root, scratch, bundle_id = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
main = (root / "src/main.swift").read_text()
config, marker, _ = main.partition("\nlet application = NSApplication.shared")
if not marker:
    raise SystemExit("Cannot isolate product configuration from application startup")
(scratch / "ProductConfiguration.swift").write_text(config)

source = (root / "src/Models/SettingsState.swift").read_text()
patched = source.replace("UserDefaults.standard", "HarnessPreferences.fixture")
if source == patched or re.search(r"\b(?:UserDefaults|CFPreferences)\s*[.(]", patched):
    raise SystemExit("Cannot prove settings use only the isolated suite")
(scratch / "SettingsState.swift").write_text(patched)

with (root / "Info.plist").open("rb") as f:
    version = plistlib.load(f)
for mode in ("sdk", "fallback"):
    plist = {"CFBundleIdentifier": f"{bundle_id}.{mode}", "CFBundleName": "DieCloud panel smoke",
             "CFBundleShortVersionString": version["CFBundleShortVersionString"], "CFBundleVersion": version["CFBundleVersion"]}
    with (scratch / f"Fixture-{mode}.plist").open("wb") as f:
        plistlib.dump(plist, f)
PY
# Mirror build.sh's SDK gate; optional second run exercises the old-SDK solid/legacy paths.
sdk_version="$(/usr/bin/xcrun --sdk macosx --show-sdk-version)"
sdk_major="${sdk_version%%.*}"
build_and_run() {
  local mode="$1"
  shift
  printf 'AppKit test target: %s (macOS SDK %s)\n' "$mode" "$sdk_version"
  /usr/bin/xcrun swiftc -module-cache-path "$scratch/ModuleCache" -framework AppKit "$@" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$scratch/Fixture-$mode.plist" \
    "$root/src/UI/ToolbarButton.swift" "$root/src/UI/SettingsSidePanel.swift" "$root/src/UI/MainWindowGeometry.swift" \
    "$scratch/ProductConfiguration.swift" "$scratch/SettingsState.swift" \
    "$test_root/main.swift" "$test_root/ResizeGlassSmoke.swift" -o "$scratch/panel-smoke-$mode" || return "$?"
  DIECLOUD_UI_TEST_DOMAIN="$id.$mode.preferences" "$scratch/panel-smoke-$mode"
}

result=0
if [[ "$sdk_major" =~ ^[0-9]+$ ]] && (( sdk_major >= 26 )); then
  build_and_run sdk -D DIECLOUD_APPKIT_GLASS || result=$?
  if [[ "${DIECLOUD_SMOKE_INCLUDE_FALLBACK:-0}" == 1 ]]; then
    build_and_run fallback || result=$?
  fi
else
  build_and_run fallback || result=$?
fi
exit "$result"
