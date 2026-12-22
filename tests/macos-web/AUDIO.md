# Native WKWebView audio smoke

Use the Xcode command-line tools on macOS. The default run is offline:

```sh
bash tests/macos-web/audio.sh
```

An optional public-page check explicitly enables a short, low-volume SoundCloud playback attempt. Run from the repository root:

```sh
bash tests/macos-web/audio.sh . --live
```

Both runs use the shared engine, a hidden window and a fresh non-persistent store. There is no installed app, login, VPN or security change, media download, or system-volume adjustment. The online attempt uses the artist's public Unity track and only the page's actual Play control, after declining optional cookies if offered; it stops rather than clicking through an authentication overlay.

Observed on Apple Silicon macOS 27.3: the generated WAV's media clock advanced, but its media-element graph input measured zero. An internal 1 kHz oscillator fed into the actual product EQ graph then measured +8.00 dB at the +8 dB setting. Turning EQ off restored RMS; normalization applied −24 dB / 4:1. This verifies downstream processing, not live media routing or audibility. The public page returned HTTP 200, but SoundCloud's authentication overlay intercepted Play. No live playback, Pause/Resume or audible result was confirmed.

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
