#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstalledExe,
    [Parameter(Mandatory)][switch]$DisposableOfflineGuest,
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$ExpectedVersion = '5.2.2',
    [string]$Fixture = (Join-Path $PSScriptRoot '../../dev/dc51-pages.html'),
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedExeSha256,
    [ValidateRange(15, 120)][int]$TimeoutSeconds = 55
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-OfflineGuest {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or
        -not $DisposableOfflineGuest -or -not [Environment]::UserInteractive) {
        throw 'Use an interactive Windows console in a disposable, offline guest, and pass -DisposableOfflineGuest.'
    }
    # Keep local loopback available, never edit adapters/firewall/hosts, and never run in a connected CI worker.
    if (@(Get-NetAdapter -IncludeHidden | Where-Object Status -eq 'Up').Count -or
        @(Get-NetRoute | Where-Object DestinationPrefix -in @('0.0.0.0/0', '::/0')).Count) {
        throw 'Guest network is not isolated. Disconnect the guest virtual NIC using its VM controls before testing.'
    }
}

function Wait-Value([string]$Label, [scriptblock]$Probe) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $value = & $Probe
        if ($value) { return $value }
        Start-Sleep -Milliseconds 180
    } while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw "Timeout waiting for: $Label"
}

function Assert-AppAlive([Diagnostics.Process]$App) {
    $App.Refresh()
    if ($App.HasExited) { throw "The installed app exited before readiness (code $($App.ExitCode))." }
}

function Get-PlayerDebugPort {
    # Two independent environments (local UI and player) each select a free loopback port.
    # Only read the clean test user's known player data folder, never another profile.
    $root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DieCloud/WebView2Data'
    foreach ($sub in 'EBWebView/DevToolsActivePort', 'DevToolsActivePort') {
        $path = Join-Path $root $sub
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $lines = @(Get-Content -LiteralPath $path -TotalCount 1 -ErrorAction SilentlyContinue)
            if ($lines.Count -and $lines[0] -match '^[0-9]{1,5}$') {
                $port = [int]$lines[0]
                if ($port -gt 0 -and $port -lt 65536) { return $port }
            }
        }
    }
}

function Start-InstalledApp([int]$Port) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $exe
    $info.WorkingDirectory = Split-Path -Parent $exe
    $info.UseShellExecute = $false
    foreach ($key in @($info.EnvironmentVariables.Keys)) {
        if ($key -like 'WEBVIEW2_*' -or $key -eq 'DIECLOUD_NATIVE_SMTC') {
            $info.EnvironmentVariables.Remove($key)
        }
    }
    # Official WebView2 test/debug option; process-local only, no registry/policy changes.
    $info.EnvironmentVariables['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
        "--remote-debugging-address=127.0.0.1 --remote-debugging-port=$Port"
    return [Diagnostics.Process]::Start($info)
}

function Find-Button($Root, [string]$AutomationId) {
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::AutomationIdProperty, $AutomationId)
    $found = $Root.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
    if ($null -ne $found -and -not $found.Current.IsOffscreen -and $found.Current.IsEnabled) { return $found }
}

function Find-NamedButton($Root, [string]$LabelJson) {
    # Escaped source stays ASCII for both Windows PowerShell 5.1 and PowerShell 7.
    $label = ConvertFrom-Json $LabelJson
    $name = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, $label)
    $element = $Root.FindFirst([Windows.Automation.TreeScope]::Descendants, $name)
    $walker = [Windows.Automation.TreeWalker]::RawViewWalker
    for ($i = 0; $null -ne $element -and $i -lt 7; $i++) {
        if ($element.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and
            -not $element.Current.IsOffscreen -and $element.Current.IsEnabled) {
            return $element
        }
        $element = $walker.GetParent($element)
    }
}

function Find-Cinematic($Root) {
    Find-NamedButton $Root '"\u041f\u0440\u043e\u043f\u0443\u0441\u0442\u0438\u0442\u044c \u0437\u0430\u0441\u0442\u0430\u0432\u043a\u0443"'
}

function Find-Welcome($Root) {
    Find-NamedButton $Root '"\u041d\u0430\u0447\u0430\u0442\u044c \u0441\u043b\u0443\u0448\u0430\u0442\u044c"'
}

function Find-Retry($Root) {
    Find-NamedButton $Root '"\u041f\u043e\u0432\u0442\u043e\u0440\u0438\u0442\u044c"'
}

function Invoke-Button($Button) {
    $pattern = [Windows.Automation.InvokePattern]$Button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
    $pattern.Invoke()
}

function Get-WpfWindow([Diagnostics.Process]$App) {
    Assert-AppAlive $App
    if ($App.MainWindowHandle -eq [IntPtr]::Zero) { return }
    $window = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
    if ($window.Current.Name -eq 'DieCloud' -and $window.Current.FrameworkId -eq 'WPF' -and
        $window.Current.ProcessId -eq $App.Id -and -not $window.Current.IsOffscreen) {
        return $window
    }
}

function Get-VerifiedDebugServer([Diagnostics.Process]$App, [int]$Port) {
    Assert-AppAlive $App
    $bindings = @(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $Port)
    if (-not $bindings.Count) { return }
    if (@($bindings | Where-Object LocalAddress -notin @('127.0.0.1', '::1')).Count) {
        throw 'The debug socket is not restricted to loopback.'
    }
    $owners = @($bindings.OwningProcess | Select-Object -Unique)
    if ($owners.Count -ne 1) { throw 'The loopback port has ambiguous ownership.' }
    $currentId = [int]$owners[0]
    $runtime = Get-CimInstance Win32_Process -Filter "ProcessId=$currentId"
    if (-not $runtime -or $runtime.Name -ne 'msedgewebview2.exe' -or
        $runtime.ExecutablePath -notmatch '(?i)[\\/]Microsoft[\\/]EdgeWebView[\\/]Application[\\/]') {
        throw 'A Microsoft Evergreen WebView2 Runtime did not own the debug listener.'
    }
    for ($i = 0; $i -lt 12; $i++) {
        $current = Get-CimInstance Win32_Process -Filter "ProcessId=$currentId"
        if ($null -eq $current) { break }
        if ([int]$current.ParentProcessId -eq $App.Id) { return $runtime }
        $currentId = [int]$current.ParentProcessId
        if ($currentId -le 0) { break }
    }
    throw 'The WebView2 listener did not belong to this installed DieCloud process.'
}

function Get-PageDebugger($Http, [int]$Port) {
    try {
        $raw = $Http.GetStringAsync("http://127.0.0.1:$Port/json/list").GetAwaiter().GetResult()
    } catch [Net.Http.HttpRequestException], [Threading.Tasks.TaskCanceledException] { return }
    $pages = @((ConvertFrom-Json -InputObject $raw) | Where-Object type -eq 'page')
    if (-not $pages.Count) { return }
    if ($pages.Count -ne 1) { throw 'The WebView has more than one page target.' }
    $url = [Uri]$pages[0].webSocketDebuggerUrl
    if ($url.Scheme -ne 'ws' -or $url.Host -ne '127.0.0.1' -or $url.Port -ne $Port -or
        $url.UserInfo -or $url.Query -or $url.Fragment -or $url.AbsolutePath -notmatch '^/devtools/page/[0-9a-fA-F]+$') {
        throw 'Unexpected debugger endpoint for installed WebView2.'
    }
    return $url
}

function Send-TextCommand([string]$Name, [hashtable]$Arguments, $Cancellation) {
    $script:nextId++
    $commandId = $script:nextId
    $text = ConvertTo-Json -InputObject @{ id = $commandId; method = $Name; params = $Arguments } -Depth 10 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    $segment = [ArraySegment[byte]]::new($bytes)
    $null = $script:socket.SendAsync($segment, [Net.WebSockets.WebSocketMessageType]::Text, $true, $Cancellation).GetAwaiter().GetResult()
    return $commandId
}

function Receive-TextMessage($Cancellation) {
    $buffer = [byte[]]::new(8192)
    $stream = [IO.MemoryStream]::new()
    try {
        do {
            $result = $script:socket.ReceiveAsync([ArraySegment[byte]]::new($buffer), $Cancellation).GetAwaiter().GetResult()
            if ($result.MessageType -ne [Net.WebSockets.WebSocketMessageType]::Text) { throw 'Debugger closed or sent a non-text message.' }
            $stream.Write($buffer, 0, $result.Count)
            if ($stream.Length -gt 2097152) { throw 'Unexpectedly large debugger response.' }
        } until ($result.EndOfMessage)
        return (ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($stream.ToArray())))
    } finally { $stream.Dispose() }
}

function Invoke-Debug([string]$Name, [hashtable]$Arguments = @{}) {
    $cancel = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(10))
    try {
        $id = Send-TextCommand $Name $Arguments $cancel.Token
        while ($true) {
            $message = Receive-TextMessage $cancel.Token
            if ($message.PSObject.Properties['id'] -and $message.id -eq $id) {
                if ($message.PSObject.Properties['error']) {
                    $cdpError = $message.error
                    if ($Name -ceq 'Runtime.evaluate' -and $cdpError.code -eq -32000 -and
                        $cdpError.message -match '(?i)execution context was destroyed|cannot find (?:default |an? |the )?(?:execution )?context') {
                        return $null # Navigation is replacing the JavaScript context; a poll will retry.
                    }
                    throw "Debugger error in ${Name}: $($cdpError.message)"
                }
                return $message.result
            }
            if ($message.PSObject.Properties['method'] -and $message.method -eq 'Fetch.requestPaused') {
                $request = $message.params
                # Isolated fixture only: use the app's normal SoundCloud route locally
                # without contacting the site or allowing credentials/external requests.
                if ($request.request.url -ceq 'https://soundcloud.com/' -and $request.request.method -ceq 'GET' -and
                    $request.resourceType -ceq 'Document' -and $script:fixtureRequests -eq 0) {
                    $script:mockId = Send-TextCommand 'Fetch.fulfillRequest' @{
                        requestId = $request.requestId; responseCode = 200
                        responseHeaders = @(
                            @{ name = 'Content-Type'; value = 'text/html; charset=utf-8' }
                            @{ name = 'Cache-Control'; value = 'no-store' }
                            @{ name = 'Content-Security-Policy'; value = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; media-src data:; connect-src 'none'; base-uri 'none'" }
                        )
                        body = $fixtureBody
                    } $cancel.Token
                    $script:fixtureRequests++
                } else {
                    $null = Send-TextCommand 'Fetch.failRequest' @{
                        requestId = $request.requestId; errorReason = 'BlockedByClient'
                    } $cancel.Token
                }
            } elseif ($message.PSObject.Properties['id'] -and $message.id -eq $script:mockId -and
                $message.PSObject.Properties['error']) {
                throw "Failed to activate the offline fixture: $($message.error.message)"
            }
        }
    } finally { $cancel.Dispose() }
}

function Eval-FalseOrValue([string]$Code) {
    $response = Invoke-Debug 'Runtime.evaluate' @{expression = $Code; returnByValue = $true}
    if ($null -eq $response) { return $false }
    if ($response.PSObject.Properties['exceptionDetails']) { throw 'Runtime failed to evaluate fixture assertions.' }
    if ($response.result.PSObject.Properties['value']) { return $response.result.value }
    return $false
}

function Close-OwnedApp([Diagnostics.Process]$App) {
    if ($null -eq $App) { return }
    try {
        $App.Refresh()
        if ($App.HasExited) { throw "DieCloud exited before a normal close (code $($App.ExitCode))." }
        if (-not $App.CloseMainWindow() -or -not $App.WaitForExit(6000)) {
            throw 'DieCloud did not close normally.'
        }
        if ($App.ExitCode -ne 0) { throw "DieCloud exit code $($App.ExitCode)." }
    } finally {
        $App.Refresh()
        if (-not $App.HasExited) { $App.Kill(); $null = $App.WaitForExit(6000) }
        $App.Dispose()
    }
}

function Assert-InnoInstallRegistration([string]$Executable) {
    $shortDisplay = $ExpectedVersion -replace '^(\d+\.\d+)\.0$', '$1'
    $subKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{D1EC10UD-5010-4A21-853B-EF0759B9DAFA}_is1'
    foreach ($view in @([Microsoft.Win32.RegistryView]::Registry32, [Microsoft.Win32.RegistryView]::Registry64)) {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, $view)
        try {
            $entry = $base.OpenSubKey($subKey, $false)
            if ($null -eq $entry) { continue }
            try {
                $location = [string]$entry.GetValue('InstallLocation', '')
                $displayVersion = [string]$entry.GetValue('DisplayVersion', '')
                if ($displayVersion -cnotin @($ExpectedVersion, $shortDisplay) -or [string]::IsNullOrWhiteSpace($location)) { continue }
                $expected = Join-Path $location 'DieCloud.exe'
                if (Test-Path -LiteralPath $expected -PathType Leaf) {
                    $registered = (Resolve-Path -LiteralPath $expected).ProviderPath
                    if ([string]::Equals($registered, $Executable, [StringComparison]::OrdinalIgnoreCase)) { return }
                }
            } finally { $entry.Dispose() }
        } finally { $base.Dispose() }
    }
    throw "No matching per-user DieCloud $ExpectedVersion Inno Setup registration. A portable EXE is not accepted."
}

Assert-OfflineGuest
$exe = (Resolve-Path -LiteralPath $InstalledExe).ProviderPath
if ((Split-Path -Leaf $exe) -ne 'DieCloud.exe') { throw 'Point to DieCloud.exe installed by Windows Setup.' }
Assert-InnoInstallRegistration $exe
$sha = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
if ($ExpectedExeSha256 -and $sha -ne $ExpectedExeSha256) { throw 'Installed EXE SHA-256 does not match the candidate.' }
if ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe).FileVersion -notmatch ('^' + [regex]::Escape($ExpectedVersion) + '(?:\.0)?$')) {
    throw "This harness expects installed DieCloud $ExpectedVersion."
}
$osInfo = Get-CimInstance Win32_OperatingSystem
if ($osInfo.ProductType -ne 1 -or $osInfo.Version -notmatch '^10\.0\.' -or [int]$osInfo.BuildNumber -lt 14393) {
    throw 'The smoke requires a Windows 10/11 client guest, not Windows Server.'
}
$arch = @(Get-CimInstance Win32_Processor | Select-Object -ExpandProperty Architecture -Unique)
if ($arch.Count -ne 1 -or $arch[0] -notin @(9, 12)) { throw 'Unsupported Windows guest architecture.' }
$expectedMachine = if ($arch[0] -eq 9) { 0x8664 } else { 0xAA64 }
$reader = [IO.BinaryReader]::new([IO.File]::OpenRead($exe))
try {
    if ($reader.ReadUInt16() -ne 0x5A4D) { throw 'Missing executable MZ signature.' }
    $reader.BaseStream.Position = 0x3C
    $reader.BaseStream.Position = $reader.ReadUInt32()
    if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne $expectedMachine) {
        throw 'DieCloud executable is not native to the guest architecture.'
    }
} finally { $reader.Dispose() }
$roaming = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'DieCloud'
$local = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DieCloud'
if ((Test-Path -LiteralPath $roaming) -or (Test-Path -LiteralPath $local) -or (Get-Process DieCloud -ErrorAction SilentlyContinue)) {
    throw 'This is not a clean first launch. Use a fresh Windows user/snapshot; the script never deletes a profile.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -AssemblyName System.Net.Http
$fixtureText = Get-Content -Raw -Encoding UTF8 -LiteralPath $Fixture
# Expose the Next selector for native transport.
$fixtureText = $fixtureText.Replace('skipControl" data-event="next"', 'skipControl skipControl__next" data-event="next"')
if (-not $fixtureText.Contains('skipControl__next') -or -not $fixtureText.Contains('fixtureEvents')) {
    throw 'Wrong fixture file: use the project-owned dev/dc51-pages.html.'
}
$fixtureBody = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($fixtureText))
$port = 0
$handler = [Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$http = [Net.Http.HttpClient]::new($handler)
$http.Timeout = [TimeSpan]::FromSeconds(2)
$app = $null
$socket = $null
$script:nextId = 0
$script:mockId = -1
$script:fixtureRequests = 0
try {
    $app = Start-InstalledApp $port
    $window = Wait-Value 'native visible DieCloud WPF window' { Get-WpfWindow $app }
    # Reduced motion or an inaccessible/late WebView may skip the animation.
    # Otherwise exercise its real accessibility button before accepting welcome.
    $null = Wait-Value 'first-run intro or welcome action' {
        Assert-AppAlive $app
        $skip = Find-Cinematic $window
        if ($skip) {
            # The film may finish between discovery and UIA invocation.
            try { Invoke-Button $skip; return $true }
            catch [System.Windows.Automation.ElementNotAvailableException] { }
        }
        if (Find-Welcome $window) { return $true }
    }
    $welcome = Wait-Value 'first-run welcome action' { Assert-AppAlive $app; Find-Welcome $window }
    Invoke-Button $welcome
    $retry = Wait-Value 'native retry action after offline navigation' { Assert-AppAlive $app; Find-Retry $window }
    $port = Wait-Value 'player environment debug port' { Get-PlayerDebugPort }
    $runtime = Wait-Value 'owned loopback-only Microsoft Evergreen listener' { Get-VerifiedDebugServer $app $port }
    $wsUrl = Wait-Value 'WebView page debugger' { Get-PageDebugger $http $port }
    $socket = [Net.WebSockets.ClientWebSocket]::new()
    $socket.Options.Proxy = [Net.WebProxy]::new()
    $connectCancel = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
    try { $null = $socket.ConnectAsync($wsUrl, $connectCancel.Token).GetAwaiter().GetResult() }
    finally { $connectCancel.Dispose() }

    $null = Invoke-Debug 'Fetch.enable' @{patterns = @(@{urlPattern = '*'; requestStage = 'Request'})}
    Invoke-Button $retry
    $dom = Wait-Value 'local fixture with actual embedded theme and webview viewport' {
        Assert-AppAlive $app
        Eval-FalseOrValue @'
(() => {
  const b = document.querySelector('[data-dc-playerbar]');
  const r = b?.getBoundingClientRect();
  if (location.href !== 'https://soundcloud.com/' || !window.chrome?.webview ||
      !window.__diecloude || !window.fixtureEvents || !r || r.width < 600 || r.height < 30 ||
      document.querySelectorAll('[data-dc-playerbar]').length !== 1) return false;
  return {width: innerWidth, height: innerHeight, playerWidth: r.width, playerHeight: r.height};
})()
'@
    }
    if ($script:fixtureRequests -ne 1) { throw 'No unique in-process mocked request backed that DOM.' }
    $commandPassed = Eval-FalseOrValue @'
(() => {
  const api = window.__diecloude;
  if (typeof api.openCommands !== 'undefined' || document.getElementById('dc-player-commands')) return false;
  return api.next() && fixtureEvents.length === 1 && fixtureEvents[0] === 'next';
})()
'@
    if (-not $commandPassed) { throw 'Native Next transport did not dispatch the local fixture button exactly once, or the retired desk survived.' }
    $socket.Dispose()
    $socket = $null
    $closing = $app
    $app = $null
    Close-OwnedApp $closing
    $settings = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $roaming 'settings.json') | ConvertFrom-Json
    if ($settings.ApprovedCinematicAttempted -ne $true -or $settings.ApprovedCinematicConsumed -ne $true) { throw 'Approved cinematic attempt and consumption were not persisted.' }
    if ($settings.WelcomeShown -ne $true) { throw 'Welcome dismissal was not persisted to actual application settings.' }

    Assert-OfflineGuest
    $secondPort = 0
    $app = Start-InstalledApp $secondPort
    $window = Wait-Value 'WPF window on actual restart' { Get-WpfWindow $app }
    $null = Wait-Value 'native offline retry after restart' { Assert-AppAlive $app; Find-Retry $window }
    $null = Wait-Value 'owned actual WebView2 restart' {
        $p = Get-PlayerDebugPort
        if ($p) { Get-VerifiedDebugServer $app $p }
    }
    if ((Find-Welcome $window) -or (Find-Cinematic $window)) { throw 'First-run welcome or cinematic reappeared despite saved dismissal.' }
    $closing = $app
    $app = $null
    Close-OwnedApp $closing
    $crashLog = Join-Path $roaming 'crash.log'
    if ((Test-Path -LiteralPath $crashLog) -and (Get-Item -LiteralPath $crashLog).Length -gt 0) {
        throw 'The app wrote a crash log during the smoke.'
    }
    [PSCustomObject]@{
        result = 'PASS'
        os = $osInfo.Caption
        osBuild = $osInfo.BuildNumber
        nativeArchitecture = $(if ($arch[0] -eq 9) { 'x64' } else { 'ARM64' })
        executableSha256 = $sha
        evergreenRuntime = [Diagnostics.FileVersionInfo]::GetVersionInfo($runtime.ExecutablePath).FileVersion
        fixtureDom = $dom
        verified = @('first-run native WPF shell', 'normal offline error and Retry', 'actual Evergreen WebView2',
            'embedded player design rendered from local fixture', 'native next dispatched once; old desk absent', 'welcome setting persisted across native restart')
    } | ConvertTo-Json -Depth 5
} finally {
    if ($null -ne $socket) { $socket.Dispose() }
    if ($null -ne $app) {
        try { Close-OwnedApp $app }
        catch { Write-Warning "Cleanup after failed smoke: $_" }
    }
    $http.Dispose()
}
