#!/usr/bin/env bash
# No network, browser login, persistent profile, visible window or physical output.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
d="$(mktemp -d "${TMPDIR:-/tmp}/dc51-wav.XXXXXXXX")"
trap 'rm -rf -- "$d"' EXIT
cp "$root/resources/theme-engine.js" "$d/engine.js"
python3 - "$d/index.html" <<'PY'
import base64, io, math, struct, sys, wave
from pathlib import Path
out=io.BytesIO()
with wave.open(out, 'wb') as wav:
    wav.setparams((1,2,48000,0,'NONE','not compressed'))
    one=b''.join(struct.pack('<h', int(1800*math.sin(math.tau*1000*i/48000))) for i in range(48000))
    wav.writeframes(one*12)
raw=base64.b64encode(out.getvalue()).decode()
Path(sys.argv[1]).write_text('''<!doctype html><meta charset=utf-8><title>DieCloud local audio</title>
<audio id="qa" preload="none"></audio>
<script>
const bytes=Uint8Array.from(atob("'''+raw+'''"),x=>x.charCodeAt(0));
document.getElementById("qa").src=URL.createObjectURL(new Blob([bytes],{type:"audio/wav"}));
</script>
''')
PY
xcrun swiftc -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macosx15.0" \
    -module-cache-path "$d/modules" "$root/tests/macos-web/media-source.swift" -o "$d/Smoke"
"$d/Smoke" "$d"
