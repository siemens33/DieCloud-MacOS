#!/bin/bash
# Exercise the real AppKit window and local bridge against a file-only player.
set -euo pipefail
ulimit -c 0
test_root="$(cd -- "$(dirname -- "$0")" && pwd -P)"
root="${1:-$(cd -- "$test_root/../.." && pwd -P)}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-macos-ui.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
contents="$scratch/DieCloudTest.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$root/resources/"{adblock-rules.json,theme-engine.js,shell.html,first-launch.mp4} "$contents/Resources/"
cp "$root/dev/dc51-pages.html" "$contents/Resources/fixture.html"
/usr/bin/python3 - "$root" "$contents" <<'PY'
import plistlib, sys, uuid
from pathlib import Path
root, contents = map(Path, sys.argv[1:])
with (root / "Info.plist").open("rb") as stream:
    metadata = plistlib.load(stream)
metadata["CFBundleIdentifier"] = "org.diecloud.testing.panel." + str(uuid.uuid4()).lower()
metadata["CFBundleExecutable"] = "DieCloudTest"
with (contents / "Info.plist").open("wb") as stream:
    plistlib.dump(metadata, stream)
fixture = contents / "Resources/fixture.html"
page = fixture.read_text()
if '<head>' not in page:
    raise SystemExit("Local fixture head missing; refusing network-capable test")
policy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
fixture.write_text(page.replace('<head>', '<head><meta http-equiv="Content-Security-Policy" content="' + policy + '">', 1))
PY
xcrun swiftc -warnings-as-errors -D DIECLOUD_UI_SMOKE -target "$(uname -m)-apple-macos14.0" \
    "$root"/src/*/*.swift "$test_root"/*.swift -o "$contents/MacOS/DieCloudTest"
if [[ "${DIECLOUD_UI_LEGACY_ONLY:-0}" != 1 ]]; then
    "$contents/MacOS/DieCloudTest" --temporary-profile
fi
"$contents/MacOS/DieCloudTest" --temporary-profile --legacy-cinematic-fixture
