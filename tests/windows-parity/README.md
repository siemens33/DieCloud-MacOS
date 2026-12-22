# DieCloud 5.1 Windows parity offline checks

Run with Python 3 and .NET SDK 8:

```sh
python3 run.py --repo /path/to/diecloud --dotnet /path/to/dotnet
```

The harness compiles the current production startup-route method verbatim, replacing WPF, updater, WebView2, and Xray dependencies with in-memory fakes. The startup-related tests verify calls and state; no real network, VPN, credentials, or user profile are involved. The three accent cases compile the original Windows settings and VPN-record model. The checked cases are not substitutes for Windows runtime/manual acceptance, system-color notifications, or an end-to-end VPN handshake.

The independent `tests/windows-core/SettingsChecks.csproj` suite retains its nine persistence/migration cases. The normal WPF Release cross-build also passed (four older warnings from the SMTC stub).
