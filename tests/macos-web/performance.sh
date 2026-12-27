#!/usr/bin/env bash
# Native offscreen performance check; compare an identified local baseline to the current source.
set -euo pipefail
testdir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$testdir/../.." && pwd)"
old="${1:?Usage: bash tests/macos-web/performance.sh /path/to/baseline-theme-engine.js}"
export SDKROOT="$(xcrun --show-sdk-path)"
d="$(mktemp -d "${TMPDIR:-/tmp}/dc51-perf.XXXXXXXX")"
trap 'rm -rf -- "$d"' EXIT
cp "$old" "$d/old.js"
cp "$root/resources/theme-engine.js" "$d/new.js"
python3 - "$root/dev/dc51-pages.html" "$d/fixture.html" <<'PY'
from pathlib import Path
import sys
a,b=map(Path,sys.argv[1:])
s=a.read_text()
needle='<head>'
assert needle in s
c='<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:; connect-src \'none\'; form-action \'none\'">'
b.write_text(s.replace(needle,needle+c,1))
PY
xcrun swiftc -parse-as-library -sdk "$SDKROOT" -target "$(uname -m)-apple-macosx15.0" \
    -module-cache-path "$d/modules" "$testdir/Performance.swift" -o "$d/Perf"
"$d/Perf" "$d"
