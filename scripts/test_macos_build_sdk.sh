#!/usr/bin/env bash
# Test build.sh's SDK gate and compiler arguments without compiling or accessing the network.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/bin" "$stage/project"
cp "$root/build.sh" "$stage/project/"
mkdir "$stage/project/src"
printf '%s\n' '// Offline SDK selection fixture' > "$stage/project/src/main.swift"
cp "$root/Info.plist" "$root/README.md" "$root/CHANGELOG.md" "$root/RELEASE_NOTES.md" "$stage/project/"
mkdir "$stage/project/scripts" "$stage/project/windows"
cp "$root/scripts/check_version.py" "$stage/project/scripts/"
cp "$root/windows/DieCloud.csproj" "$root/windows/app.manifest" "$stage/project/windows/"
cat > "$stage/bin/uname" <<'STUB'
#!/bin/sh
echo Darwin
STUB
cat > "$stage/bin/xcrun" <<'STUB'
#!/bin/sh
case "$*" in
  '--sdk macosx --show-sdk-version') printf '%s\n' "$TEST_SDK" ;;
  '--sdk macosx --show-sdk-path') echo /fake-sdk ;;
  '--find swiftc') printf '%s\n' "$STUB_SWIFTC" ;;
  *) exit 88 ;;
esac
STUB
cat > "$stage/bin/swiftc" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$SWIFT_ARGS"
exit 86
STUB
chmod +x "$stage"/bin/*
export PATH="$stage/bin:$PATH"
export STUB_SWIFTC="$stage/bin/swiftc"
export SWIFT_ARGS="$stage/swift-args"

run_fixture() {
  local expected="$1"
  local status=0
  zsh "$stage/project/build.sh" >"$stage/log" 2>&1 || status=$?
  if [[ "$status" != "$expected" ]]; then
    cat "$stage/log" >&2
    printf 'Expected fixture status %s, got %s.\n' "$expected" "$status" >&2
    return 1
  fi
}
export TEST_SDK=13.6
run_fixture 1
grep -Fq 'SDK macOS 14' "$stage/log"
test ! -e "$stage/project/build"
test ! -e "$SWIFT_ARGS"

for sdk in 14.0 15.5 26.5 27.3; do
  export TEST_SDK="$sdk"
  run_fixture 86
  grep -Fxq -- '-sdk' "$SWIFT_ARGS"
  grep -Fxq -- '/fake-sdk' "$SWIFT_ARGS"
  grep -Fxq -- 'arm64-apple-macos14.0' "$SWIFT_ARGS"
done
printf '%s\n' 'macOS SDK contract: minimum deployment and compiler selection passed.'
