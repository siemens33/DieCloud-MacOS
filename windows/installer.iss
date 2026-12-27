#define MyAppName "DieCloud"
#define MyAppPublisher "siemens"
#define MyAppURL "https://github.com/siemens33/DieCloud-MacOS"
#define MyAppExeName "DieCloud.exe"
#ifndef MyAppVersion
  #error Invoke windows/build.ps1 to pass the validated release version.
#endif
#ifndef MyDisplayVersion
  #error Pass the public version label from check_version.py --display.
#endif
#ifndef PublishDir
  #error Invoke windows/build.ps1 to pass the verified publish directory.
#endif
#ifndef AllowedArchitectures
  #error Invoke windows/build.ps1 to select the target architecture.
#endif

[Setup]
; Preserve the old AppId, per-user scope and install mode for in-place upgrades.
AppId={{D1EC10UD-5010-4A21-853B-EF0759B9DAFA}
AppName={#MyAppName}
AppVersion={#MyDisplayVersion}
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductTextVersion={#MyDisplayVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}
DefaultDirName={autopf}\{#MyAppName}
DisableProgramGroupPage=yes
MinVersion=10.0.14393
PrivilegesRequired=lowest
ArchitecturesAllowed={#AllowedArchitectures}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
SetupIconFile=resources\DieCloudIcon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
; Registration is advisory: fixed / policy-managed runtimes can work without a pv value.
; No implicit download, admin elevation, unattended prompts or installation of executables.
Filename: "https://developer.microsoft.com/microsoft-edge/webview2/#download"; Description: "{cm:WebViewInfo}"; Flags: shellexec nowait postinstall skipifsilent unchecked; Check: NoRuntimeRegistration

[CustomMessages]
russian.WebViewInfo=WebView2 не зарегистрирован: открыть страницу Microsoft Evergreen
english.WebViewInfo=WebView2 not registered: open the Microsoft Evergreen download page

[Code]
function HasRuntimeVersion(Root: Integer): Boolean;
var
  Value: String;
  Version: Int64;
begin
  Result := False;
  if RegQueryStringValue(Root, 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Value) then
    if StrToVersion(Value, Version) then
      Result := Version > 0;
end;

function NoRuntimeRegistration: Boolean;
begin
  Result := not (HasRuntimeVersion(HKLM32) or HasRuntimeVersion(HKCU32));
  if Result and IsWin64 then
    Result := not (HasRuntimeVersion(HKLM64) or HasRuntimeVersion(HKCU64));
end;
