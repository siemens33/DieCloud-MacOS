# Windows media controls

The default 5.1 Windows launch leaves WebView2's system media behavior alone. The foreground F7/F8/F9 controls and the normal focused hardware-key fallback remain available once the trusted player page is ready.

The explicit native-SMTC preview uses Windows' desktop SMTC API and the experimental per-WebView media ownership switch. To try it for **one launch**, open PowerShell in the directory containing DieCloud.exe:

```powershell
$env:DIECLOUD_NATIVE_SMTC = '1'
try { Start-Process .\DieCloud.exe -Wait } finally { Remove-Item Env:DIECLOUD_NATIVE_SMTC }
```

Quit existing DieCloud windows before trying it. No global keyboard hooks, machine setting changes, or separate artwork downloads are involved. If native SMTC can't bind, the normal browser/foreground path remains available. The preview does not download artwork for the Windows card.

Run the offline controller contract checks with `dotnet run --project tests/windows-smtc/ContractChecks.csproj`. It compiles the actual C# controller and router with WinRT/Dispatcher doubles; this does not measure Windows hardware or application launch behavior. The separate WPF build resolves the real Windows SDK projection.

On real Windows 10/11, verify the default and preview as separate launches: play a track, compare title and track time in the system card, use Play/Pause/Previous/Next/seek while foreground and minimized, verify one action per press and no duplicate card, test offline/title recovery and exit. Test with Xray enabled as well as the default route. Test x64 and arm64 separately where available.
