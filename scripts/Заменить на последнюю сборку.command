#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/DieCloud.app"
[[ -d "$APP" ]] || { print -u2 "Сначала собери DieCloud: $ROOT/build.sh"; exit 1; }
codesign --verify --deep --strict "$APP"
printf 'Локальная сборка: %s\n' "$APP"
printf 'Установленная версия не меняется автоматически. Перенеси приложение через Finder после проверки.\n'
open -R "$APP"
