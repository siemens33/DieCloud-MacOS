#!/bin/zsh
# Accept a direct "bash build.sh" or "sh build.sh" invocation as well.
# Keep the guard above zsh-specific syntax.
if [ -z "${ZSH_VERSION:-}" ]; then
  exec /bin/zsh -f "$0" "$@"
fi
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")" && pwd -P)"
[[ "$(uname -s)" == Darwin ]] || { print -u2 "DieCloud для macOS собирается только на macOS."; exit 1; }
[[ -f "$ROOT/scripts/check_version.py" && -f "$ROOT/Info.plist" ]] || {
  print -u2 "Нужны все исходники проекта: распакуйте ZIP полностью."
  exit 1
}
# Check Xcode first; macOS's python3 forwarding stub may itself require the CLT.
if ! SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)" || [[ -z "$SDK_VERSION" ]]; then
  print -u2 "Не найден SDK macOS. Выполните xcode-select --install; если Xcode уже установлен, откройте его и завершите первоначальную настройку."
  exit 1
fi
SDK_MAJOR="${SDK_VERSION%%.*}"
if [[ "$SDK_MAJOR" != <-> ]] || (( SDK_MAJOR < 14 )); then
  print -u2 "Нужен SDK macOS 14 или новее. Текущий SDK: $SDK_VERSION."
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  print -u2 "Не найден Python 3. Установите Xcode Command Line Tools или Python 3."
  exit 1
fi
VERSION="$(python3 "$ROOT/scripts/check_version.py" --display)"
BUILD="$ROOT/build"
[[ ! -L "$BUILD" ]] || { print -u2 "build не должен быть символической ссылкой."; exit 1; }
mkdir -p "$BUILD"
# Stage outside synced folders. Finder and File Provider can attach metadata
# to a new .app in Documents between compilation and codesign.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-macos.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

APP="$STAGE/DieCloud.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
ICONSET="$STAGE/DieCloud.iconset"
mkdir -p "$MACOS" "$RESOURCES" "$ICONSET"

if ! SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)" ||
   ! SWIFTC="$(xcrun --find swiftc)" || [[ -z "$SDK_PATH" || -z "$SWIFTC" ]]; then
  print -u2 "Не найдены SDK или компилятор Swift. Проверьте xcode-select -p и состояние Xcode."
  exit 1
fi
SOURCES=("$ROOT"/src/**/*.swift)
COMMON=(-O -whole-module-optimization -sdk "$SDK_PATH" -framework AppKit -framework WebKit -framework QuartzCore -framework Network -framework Security -framework MediaPlayer)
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
    if ! curl --proto '=https' -fL --retry 3 --connect-timeout 15 --max-time 180 \
      "https://github.com/XTLS/Xray-core/releases/download/$XRAY_TAG/$asset" -o "$zip_path"; then
      print -u2 "Не удалось загрузить зависимость Xray ($asset) с GitHub. Проверьте доступ к GitHub и повторите сборку."
      exit 1
    fi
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
  cp -X "$unpacked/xray" "$RESOURCES/xray-$arch"
  cp -X "$unpacked/LICENSE" "$RESOURCES/Xray-LICENSE-$arch.txt"
  lipo "$RESOURCES/xray-$arch" -verify_arch "$arch"
done

cp -X "$ROOT/Info.plist" "$CONTENTS/Info.plist"
cp -X "$ROOT/THIRD_PARTY_NOTICES.md" "$RESOURCES/THIRD_PARTY_NOTICES.md"
cp -X "$ROOT/RELEASE_NOTES.md" "$RESOURCES/RELEASE_NOTES.md"
python3 "$ROOT/scripts/build_shell.py" --check
cp -X "$ROOT/ui/fonts/OFL.txt" "$RESOURCES/Onest-OFL.txt"
cp -X "$ROOT/resources/shell.html" "$RESOURCES/shell.html"
cp -X "$ROOT/resources/first-launch.mp4" "$RESOURCES/first-launch.mp4"
cp -X "$ROOT/resources/theme-engine.js" "$RESOURCES/theme-engine.js"
cp -X "$ROOT/resources/adblock-rules.json" "$RESOURCES/adblock-rules.json"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$ROOT/resources/DieCloudeIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2))
  sips -z "$d" "$d" "$ROOT/resources/DieCloudeIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RESOURCES/DieCloud.icns"

chmod 755 "$MACOS/DieCloud" "$RESOURCES/xray-arm64" "$RESOURCES/xray-x86_64"
# Test build: an ad-hoc signature only, not Developer ID or notarization.
for binary in "$RESOURCES/xray-arm64" "$RESOURCES/xray-x86_64"; do
  codesign --force --sign - "$binary"
done
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Leave the previous successful output untouched until the new bundle is verified.
if [[ -e "$BUILD/DieCloud.app" ]]; then
  mv "$BUILD/DieCloud.app" "$STAGE/previous.app"
fi
if ! mv "$APP" "$BUILD/DieCloud.app" || ! codesign --verify --deep --strict "$BUILD/DieCloud.app"; then
  if [[ -d "$BUILD/DieCloud.app" ]]; then mv "$BUILD/DieCloud.app" "$STAGE/invalid.app"; fi
  if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$BUILD/DieCloud.app"; fi
  exit 1
fi
printf 'DieCloud %s: %s\n' "$VERSION" "$BUILD/DieCloud.app"
