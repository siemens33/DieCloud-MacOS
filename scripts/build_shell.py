"""Build the two offline, self-contained assets read by both desktop hosts."""
import argparse
import base64
import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / "ui"
ASSETS = ROOT / "resources"


def read(path):
    return path.read_text(encoding="utf-8")


def encoded(data):
    return base64.b64encode(data).decode("ascii")


def build(check=False):
    tokens = read(UI / "tokens.css")
    for language in ("latin", "cyrillic"):
        source = (UI / "fonts" / f"onest-{language}.woff2").read_bytes()
        tokens = tokens.replace(f"@{language.upper()}@", encoded(source))
    code = read(UI / "shell.js")
    digest = encoded(hashlib.sha256(code.encode("utf-8")).digest())
    page = (read(UI / "shell.html").replace("@SCRIPT@", code).replace("@HASH@", digest)
            .replace("@CSS@", tokens + read(UI / "shell.css")))
    outputs = {"shell.html": page}
    source = read(ASSETS / "theme-engine.js")
    start, end = "/* BEGIN GENERATED STYLE */", "/* END GENERATED STYLE */"
    head, rest = source.split(start)
    _, tail = rest.split(end)
    styles = tokens + read(UI / "player.css")
    if "`" in styles or "$"+"{" in styles:
        raise ValueError("Unsafe JavaScript template in player CSS")
    outputs["theme-engine.js"] = head + start + "\n" + styles + end + tail
    for name, value in outputs.items():
        path = ASSETS / name
        if not path.exists() or read(path) != value:
            if check:
                raise SystemExit(f"{name} is stale. Run python3 scripts/build_shell.py")
            path.write_bytes(value.encode("utf-8"))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--check", action="store_true")
    build(cli.parse_args().check)
