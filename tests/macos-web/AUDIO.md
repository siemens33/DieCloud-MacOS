# Native WKWebView audio smoke

Run bash tests/macos-web/audio.sh with the macOS command-line tools. The test only opens a generated local 1 kHz fixture in a hidden, non-persistent WebKit view. A zero-gain node after the analyser prevents physical audio output. There is no network access, account, installed application or system-volume change. A generated oscillator is injected into the production filter chain to measure downstream EQ, bypass and normalization. This alone is not evidence that a real media element was routed into the graph; run the decoded WAV test below as well.

## Offline decoded WAV and transport

Run `bash tests/macos-web/media-source.sh` (macOS 15+ and developer command-line tools).
The exact embedded theme engine runs in a non-persistent native WebKit view against a
12-second generated WAV in a blob URL. After instantiating the production media graph,
the harness disconnects the physical output and measures the decoded media signal
after the real filters. It also calls the production pause, seek and resume actions.
On Apple Silicon / macOS 27.3 the media RMS changed 0.01940 → 0.04879 (+8.01 dB)
when selecting +8 dB and reset to 0.01941 on disabling EQ. The paused playhead stayed
at 3.27 seconds; it then sought to 7.00 seconds and resumed to 7.40 seconds.
This does not validate SoundCloud, app-bundle output routing, a physical audio
device or Windows.
