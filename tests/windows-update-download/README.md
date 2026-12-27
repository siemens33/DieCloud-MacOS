# Verified Windows update transfer (offline)

From the repository root with .NET 10 SDK:

```sh
dotnet run --project tests/windows-update-download/TransferChecks.csproj -c Release
```

This suite links the production downloader, release/URL/manifest policy and
plain-text offer presentation. A mock HTTP handler supplies synthetic non-executable
bytes; no network, installer, browser or real profile is used. It exercises
the exact release identity, redirects, manifest/size/hash checks, progress,
partial cleanup, cancellation, re-verification of a modified file, and bounded
release notes. A separate Windows parity harness exercises the production
startup updater gate after first-launch cinematic and welcome.

The WPF offer itself requires Windows to run; cross-compiling it is not a
substitute for interactive Windows smoke testing.
