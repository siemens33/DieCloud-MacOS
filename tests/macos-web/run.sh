#!/bin/bash
# Uses AppKit/WebKit from the local macOS SDK. No app install, profile access, or network.
set -euo pipefail
ulimit -c 0
[[ "$(uname -s)" == Darwin ]] || { echo "This smoke runs in native WKWebView on macOS." >&2; exit 1; }
test_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)"
root="${1:-$(cd -- "$test_dir/../.." && pwd -P)}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-wk-smoke.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/fixture"
/usr/bin/shasum -a 256 "$root/resources/theme-engine.js" "$root/dev/dc51-pages.html"
/usr/bin/xcrun swiftc -parse-as-library -module-cache-path "$scratch/SwiftModules" -framework AppKit -framework WebKit \
  "$test_dir/main.swift" -o "$scratch/wk-smoke"
"$scratch/wk-smoke" "$root/resources/theme-engine.js" "$root/dev/dc51-pages.html" "$scratch/fixture"
