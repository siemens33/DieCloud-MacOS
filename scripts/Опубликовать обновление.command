#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(python3 "$ROOT/scripts/check_version.py" --display)"

printf 'Подготовка релиза DieCloud %s: версии согласованы.\n' "$VERSION"
printf 'Для следующих шагов открой «Сборка и проверка» в README.md.\n'
printf 'Этот скрипт не меняет файлы, не делает коммит и ничего не отправляет в GitHub.\n'
