# Isolated native WebKit command-palette smoke

On a Mac with the Xcode command-line tools, run:

```sh
bash tests/macos-web/run.sh
```

The Swift test uses a fresh non-persistent WKWebView in a hidden window. It loads one synthetic file fixture, injects the shared theme engine (only the normal settings placeholder is substituted), and blocks other main-frame destinations and embedded frames. The fixture uses the same mock player CSS classes as the Chromium command test. No installed application, browser profile, SoundCloud account, network, physical shortcuts or playback are used.

The test checks opening/filtering, focus movement and restoration, Next with click and Enter, disabled-control refusal, close and Escape, and non-leakage to an actual WKScriptMessageHandler. It is not an installation or live-site test.
