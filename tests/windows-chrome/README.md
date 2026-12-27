# Windows window chrome offline evidence

The runner extracts the current `GetWorkAreaInsets` and `TryHandleSnapButton` methods into a temporary harness with simulated Win32 calls. It requires Python 3 and the .NET 10 SDK. Run from the repository root:

```sh
python3 tests/windows-chrome/run.py --repo .
```

The harness ran on Linux without launching Windows, WPF, a VPN, WebView2, or any external network endpoint. Eight edge/corner feedback, Win11 Snap Layout hover, and a real taskbar across mixed-DPI screens are still Windows runtime checks. Verify two monitors (100% and 150%), rotated/change taskbar side, mouse and keyboard captions, opening settings at a narrow split, and retry on the offline screen. The project uses WPF's documented WindowChrome shell, with a native maximize-button hit code on Windows 11: https://learn.microsoft.com/en-us/dotnet/api/system.windows.shell.windowchrome and https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-snap-layout-menu.
