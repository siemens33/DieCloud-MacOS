#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -warnings-as-errors -target "$(uname -m)-apple-macos14.0" \
    src/Services/DiscordRPC.swift tests/discord-rpc-macos/main.swift -o "$work/rpc-test"
"$work/rpc-test"
