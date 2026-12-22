#!/bin/zsh
set -euo pipefail

if [[ $# -ne 0 && ( $# -ne 1 || "$1" != "--reveal" ) ]]; then
  print -u2 "Usage: $0 [--reveal]"
  exit 2
fi

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
DMG="$BUILD/DieCloud-macos-universal.dmg"

"$ROOT/build.sh"
STAGE="$(mktemp -d "$BUILD/.dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/volume"
ditto "$BUILD/DieCloud.app" "$STAGE/volume/DieCloud.app"
ln -s /Applications "$STAGE/volume/Программы"

# No first-run script: preserve standard macOS signature checks.
hdiutil create -volname DieCloud -srcfolder "$STAGE/volume" -format UDZO "$STAGE/DieCloud.dmg" >/dev/null
hdiutil verify "$STAGE/DieCloud.dmg"
mv -f "$STAGE/DieCloud.dmg" "$DMG"

print -r -- "Тестовый DMG (ad-hoc, без нотариальной проверки): $DMG"
if [[ $# -eq 1 ]]; then
  open -R "$DMG"
fi
