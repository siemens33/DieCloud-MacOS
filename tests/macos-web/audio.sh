#!/bin/bash
# Default: offline synthetic input. Optional explicit --live plays several seconds of an anonymous public track.
set -euo pipefail
ulimit -c 0
[[ "$(uname -s)" == Darwin ]] || { echo "This smoke requires native WKWebView on macOS." >&2; exit 1; }
test_dir="$(cd -- "$(dirname -- "$0")" && pwd -P)"
root="${1:-$(cd -- "$test_dir/../.." && pwd -P)}"
mode=offline
if [[ "${2:-}" == '--live' ]]; then mode=live; fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-audio-wk.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/fixture"
/usr/bin/shasum -a 256 "$root/resources/theme-engine.js"
/usr/bin/xcrun swiftc -parse-as-library -module-cache-path "$scratch/SwiftModules" -framework AppKit -framework WebKit \
  "$test_dir/audio.swift" -o "$scratch/wk-audio-smoke"
"$scratch/wk-audio-smoke" "$root/resources/theme-engine.js" "$scratch/fixture" "$mode"
