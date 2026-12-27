#!/bin/zsh
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)"
if ! command -v python3 >/dev/null 2>&1; then
  print -u2 "Нужен Python 3 (Xcode Command Line Tools)."
  exit 1
fi
cd "$ROOT"
# Double-click / no arguments: only the safe, local dry-run.
# A draft must be requested explicitly; this wrapper never pushes or creates tags.
exec python3 -B "$ROOT/scripts/publish_release.py" "$@"
