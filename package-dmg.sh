#!/bin/sh
# A shell-independent entry point: both "sh package-dmg.sh" and
# "zsh package-dmg.sh" work even when a ZIP extractor strips executable bits.
set -eu

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != "--reveal" ]; }; then
  printf 'Usage: %s [--reveal]\n' "$0" >&2
  exit 2
fi

ROOT="$(CDPATH= cd -- "$(dirname "$0")" && pwd -P)"
BUILD="$ROOT/build"


if [ "$(uname -s)" != Darwin ]; then
  printf 'DieCloud для macOS собирается только на macOS.\n' >&2
  exit 1
fi
if [ ! -f "$ROOT/build.sh" ] || [ ! -f "$ROOT/Info.plist" ]; then
  printf 'Не найдены исходники DieCloud. Распакуйте весь ZIP в одну папку и повторите команду.\n' >&2
  exit 1
fi
for tool in /bin/zsh ditto hdiutil; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'Не найдена необходимая системная команда: %s\n' "$tool" >&2
    exit 1
  fi
done

printf '\n[1/3] Сборка приложения DieCloud.app…\n'
# build.sh requires zsh for recursive globbing and arrays, regardless of
# the outer shell or executable permissions set by the extractor.
/bin/zsh -f "$ROOT/build.sh" || {
  build_rc=$?
  printf '\nСборка остановилась (код %s); см. первую ошибку выше. Установщик не создан заново.\n' "$build_rc" >&2
  exit "$build_rc"
}
if [ ! -d "$BUILD/DieCloud.app" ]; then
  printf 'После сборки не найдено приложение: %s\n' "$BUILD/DieCloud.app" >&2
  exit 1
fi
VERSION="$(python3 "$ROOT/scripts/check_version.py")"
DMG="$BUILD/DieCloud-$VERSION-macos-universal.dmg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/diecloud-dmg.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
printf '\n[2/3] Создание DMG…\n'
mkdir -p "$STAGE/volume"
ditto --noextattr --norsrc "$BUILD/DieCloud.app" "$STAGE/volume/DieCloud.app"
ln -s /Applications "$STAGE/volume/Программы"

# No first-run script: preserve standard macOS signature checks.
# Do not replace a previous successful DMG until the new image verifies.
hdiutil create -volname DieCloud -srcfolder "$STAGE/volume" -format UDZO "$STAGE/DieCloud.dmg"
printf '\n[3/3] Проверка образа…\n'
hdiutil verify "$STAGE/DieCloud.dmg"
mv -f "$STAGE/DieCloud.dmg" "$DMG"

printf '\nГотово: %s\nТестовая локальная сборка (ad-hoc, без нотариализации Apple).\n' "$DMG"
if [ "$#" -eq 1 ]; then
  if ! open -R "$DMG"; then
    printf 'Образ готов. Откройте его по указанному выше пути.\n' >&2
  fi
fi
