# Third-party notices

DieCloud bundles Xray-core as a separate local process.

- Project: XTLS/Xray-core
- Bundled version: v26.3.27
- Source: [official v26.3.27 release](https://github.com/XTLS/Xray-core/releases/tag/v26.3.27)
- License: Mozilla Public License 2.0. The corresponding LICENSE from the release archive is shipped alongside the binary.

DieCloud does not provide VPN servers or credentials. The application uses the WebView2 SDK from Microsoft on Windows; the Evergreen Runtime is installed separately when needed.

Self-contained Windows packages also ship Microsoft .NET and Windows Desktop Runtime components. See the accompanying `notices/` directory for the original runtime and WebView2 SDK licenses and notices from the exact NuGet packages used.

DieCloud's shared interface embeds the Onest typeface (Onest variable, Latin and Cyrillic subsets). Copyright 2021 The Onest Project Authors. Licensed under the SIL Open Font License 1.1; the full license is in `ui/fonts/OFL.txt` and packaged as `Onest-OFL.txt` on macOS and `notices/Onest-OFL.txt` on Windows. The embedded font assets originate from the [Fontsource Onest package](https://www.npmjs.com/package/@fontsource-variable/onest).
