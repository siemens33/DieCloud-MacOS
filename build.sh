#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
[[ "$(uname -s)" == Darwin ]] || { print -u2 "DieCloud для macOS собирается только на macOS."; exit 1; }
VERSION="$(python3 "$ROOT/scripts/check_version.py" --display)"
# Local builds can still use the blur fallback; CI must compile native Liquid Glass.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SDK_MAJOR="${SDK_VERSION%%.*}"
NATIVE_GLASS=0
if [[ "$SDK_MAJOR" == <-> ]] && (( SDK_MAJOR >= 26 )); then
  NATIVE_GLASS=1
fi
if [[ "${DIECLOUD_REQUIRE_APPKIT_GLASS:-0}" == 1 && "$NATIVE_GLASS" != 1 ]]; then
  print -u2 "DieCloud CI requires macOS SDK 26 or newer for native Liquid Glass; found $SDK_VERSION."
  exit 1
fi
BUILD="$ROOT/build"
[[ ! -L "$BUILD" ]] || { print -u2 "build не должен быть символической ссылкой."; exit 1; }
mkdir -p "$BUILD"
STAGE="$(mktemp -d "$BUILD/.macos.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

APP="$STAGE/DieCloud.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
ICONSET="$STAGE/DieCloude.iconset"
mkdir -p "$MACOS" "$RESOURCES" "$ICONSET"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
SWIFTC="$(xcrun --find swiftc)"
SOURCES=("$ROOT"/src/**/*.swift)
COMMON=(-O -whole-module-optimization -sdk "$SDK_PATH" -framework AppKit -framework WebKit -framework QuartzCore -framework Network -framework Security -framework MediaPlayer)
if [[ "$NATIVE_GLASS" == 1 ]]; then
  COMMON+=(-D DIECLOUD_APPKIT_GLASS)
fi

"$SWIFTC" "${COMMON[@]}" -target arm64-apple-macos14.0 "${SOURCES[@]}" -o "$STAGE/DieCloud-arm64"
"$SWIFTC" "${COMMON[@]}" -target x86_64-apple-macos14.0 "${SOURCES[@]}" -o "$STAGE/DieCloud-x86_64"
lipo -create "$STAGE/DieCloud-arm64" "$STAGE/DieCloud-x86_64" -output "$MACOS/DieCloud"
lipo "$MACOS/DieCloud" -verify_arch arm64
lipo "$MACOS/DieCloud" -verify_arch x86_64

# Pinned dependency (version and archive digests from the official release).
LOCK="$ROOT/scripts/xray-lock.json"
XRAY_TAG="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$LOCK")"
CACHE_DIR="$ROOT/.build-cache/xray-$XRAY_TAG"
mkdir -p "$CACHE_DIR"
for spec in "arm64:Xray-macos-arm64-v8a.zip" "x86_64:Xray-macos-64.zip"; do
  arch="${spec%%:*}"
  asset="${spec#*:}"
  expected="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sha256"][sys.argv[2]])' "$LOCK" "$asset")"
  cached_zip="$CACHE_DIR/$asset"
  zip_path="$STAGE/$asset"
  if [[ -f "$cached_zip" ]] && [[ "$(shasum -a 256 "$cached_zip" | cut -d ' ' -f 1)" == "$expected" ]]; then
    cp "$cached_zip" "$zip_path"
  else
    curl --proto '=https' -fL --retry 3 --connect-timeout 15 --max-time 180 \
      "https://github.com/XTLS/Xray-core/releases/download/$XRAY_TAG/$asset" -o "$zip_path"
  fi
  if [[ "$(shasum -a 256 "$zip_path" | cut -d ' ' -f 1)" != "$expected" ]]; then
    print -u2 "Не совпала SHA-256 архива $asset; сборка остановлена."
    exit 1
  fi
  # Promote only a verified archive; the build uses its private validated copy.
  if ! cmp -s "$zip_path" "$cached_zip"; then
    cache_tmp="$(mktemp "$CACHE_DIR/.archive.XXXXXX")"
    cp "$zip_path" "$cache_tmp"
    mv -f "$cache_tmp" "$cached_zip"
  fi

  unpacked="$STAGE/xray-$arch"
  ditto -x -k "$zip_path" "$unpacked"
  test -f "$unpacked/xray"
  test -f "$unpacked/LICENSE"
  cp "$unpacked/xray" "$RESOURCES/xray-$arch"
  cp "$unpacked/LICENSE" "$RESOURCES/Xray-LICENSE-$arch.txt"
  lipo "$RESOURCES/xray-$arch" -verify_arch "$arch"
done

cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$RESOURCES/THIRD_PARTY_NOTICES.md"
cp "$ROOT/RELEASE_NOTES.md" "$RESOURCES/RELEASE_NOTES.md"
cp "$ROOT/resources/theme-engine.js" "$RESOURCES/theme-engine.js"
cp "$ROOT/resources/adblock-rules.json" "$RESOURCES/adblock-rules.json"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$ROOT/resources/DieCloudeIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2))
  sips -z "$d" "$d" "$ROOT/resources/DieCloudeIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RESOURCES/DieCloude.icns"

chmod 755 "$MACOS/DieCloud" "$RESOURCES/xray-arm64" "$RESOURCES/xray-x86_64"
# Test build: an ad-hoc signature only, not Developer ID or notarization.
for binary in "$RESOURCES/xray-arm64" "$RESOURCES/xray-x86_64"; do
  codesign --force --sign - "$binary"
done
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Leave the previous successful output untouched until the new bundle is verified.
rm -rf "$BUILD/DieCloud.app"
mv "$APP" "$BUILD/DieCloud.app"
printf 'DieCloud %s: %s\n' "$VERSION" "$BUILD/DieCloud.app"
