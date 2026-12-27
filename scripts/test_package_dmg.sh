#!/usr/bin/env bash
# Test the public packager entry point without requiring Apple tools or network access.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d)"
stage="$(cd "$stage" && pwd -P)"
trap 'rm -rf "$stage"' EXIT
project="$stage/DieCloud extracted without executable bits"
mkdir -p "$stage/bin" "$project"
cp "$root/package-dmg.sh" "$project/"
touch "$project/Info.plist"
mkdir "$project/scripts"
printf 'print("5.2.0")\n' > "$project/scripts/check_version.py"
cat > "$project/build.sh" <<'STUB'
#!/bin/zsh
set -eu
[ -n "$ZSH_VERSION" ]
[[ "${TEST_BUILD_FAIL:-0}" == 0 ]] || exit 23
mkdir -p "${0:h}/build/DieCloud.app/Contents"
STUB
chmod 644 "$project/package-dmg.sh" "$project/build.sh"
cat > "$stage/bin/uname" <<'STUB'
#!/bin/sh
echo "${TEST_PLATFORM:-Darwin}"
STUB
cat > "$stage/bin/ditto" <<'STUB'
#!/bin/sh
test "$1" = --noextattr && test "$2" = --norsrc
cp -R "$3" "$4"
STUB
cat > "$stage/bin/hdiutil" <<'STUB'
#!/bin/sh
set -eu
if [ "$1" = verify ]; then
  [ "${TEST_VERIFY_FAIL:-0}" = 0 ] && grep -q '^new verified mock image$' "$2"
else
  [ "$1" = create ]
  for output do :; done
  printf 'new verified mock image\n' > "$output"
fi
STUB
cat > "$stage/bin/open" <<'STUB'
#!/bin/sh
[ "$1" = -R ] && [ -f "$2" ] && printf '%s\n' "$2" > "$REVEAL_LOG"
STUB
chmod +x "$stage"/bin/*
export PATH="$stage/bin:$PATH" REVEAL_LOG="$stage/reveal"
dmg="$project/build/DieCloud-5.2.0-macos-universal.dmg"
cd "$stage"
zsh "$project/package-dmg.sh" --reveal
test -f "$dmg"
test "$(cat "$REVEAL_LOG")" = "$dmg"
printf 'last good file\n' > "$dmg"
set +e
TEST_BUILD_FAIL=1 zsh "$project/package-dmg.sh" >"$stage/error" 2>&1
rc=$?
set -e
test "$rc" = 23
grep -q 'код 23' "$stage/error"
test "$(cat "$dmg")" = 'last good file'
if TEST_VERIFY_FAIL=1 bash "$project/package-dmg.sh"; then exit 1; fi
test "$(cat "$dmg")" = 'last good file'
if TEST_PLATFORM=Linux sh "$project/package-dmg.sh"; then exit 1; fi
bash "$project/package-dmg.sh"
test "$(cat "$dmg")" = 'new verified mock image'
test -z "$(find "$project/build" -name '.dmg.*' -print)"
printf '\nDMG contract: stripped mode, spaces, shell variants, reveal and failure preservation passed.\n'
