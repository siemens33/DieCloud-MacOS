[CmdletBinding(DefaultParameterSetName = 'Source')]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string] $Runtime = 'win-x64',

    [string] $CompilerPath,

    [Parameter(Mandatory, ParameterSetName = 'Portable')]
    [string] $PortableArchive,

    [Parameter(Mandatory, ParameterSetName = 'Portable')]
    [ValidatePattern('\A[0-9a-fA-F]{64}\z')]
    [string] $PortableSha256
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Runtime = $Runtime.ToLowerInvariant()
if (-not $IsWindows) { throw 'Run the packaging script in PowerShell 7 on Windows.' }
. (Join-Path $PSScriptRoot 'packaging.ps1')

$root = Split-Path -Parent $PSScriptRoot
$projectFile = Join-Path $PSScriptRoot 'DieCloud.csproj'
$version = & python (Join-Path $root 'scripts/check_version.py')
if ($LASTEXITCODE -ne 0) { throw "Release metadata check failed ($LASTEXITCODE)." }
$displayVersion = & python (Join-Path $root 'scripts/check_version.py') --display
if ($LASTEXITCODE -ne 0) { throw "Release display metadata check failed ($LASTEXITCODE)." }
$compiler = Find-InnoCompiler -CompilerPath $CompilerPath
$spec = Get-DieCloudInstallerSpec -Runtime $Runtime

$target = Join-Path $PSScriptRoot "build\$Runtime\artifacts"
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("diecloud-" + [guid]::NewGuid().ToString('N'))
New-Item -Path $stage -ItemType Directory | Out-Null
try {
    $publish = Join-Path $stage 'publish'
    $out = Join-Path $stage 'artifacts'
    New-Item -Path $out -ItemType Directory | Out-Null
    $portable = Join-Path $out $spec.PortableName

    if ($PSCmdlet.ParameterSetName -eq 'Portable') {
        $sourcePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PortableArchive)
        Copy-VerifiedPortableArchive -Source $sourcePath -Destination $portable -ExpectedSha256 $PortableSha256
    } else {
        $null = Get-Command dotnet -ErrorAction Stop
        $lock = Get-Content -Raw (Join-Path $root 'scripts/xray-lock.json') | ConvertFrom-Json -AsHashtable
        $dependency = if ($Runtime -eq 'win-arm64') { 'Xray-windows-arm64-v8a.zip' } else { 'Xray-windows-64.zip' }
        $expected = $lock.sha256[$dependency]
        if (-not $expected) { throw "Missing pinned SHA-256 for $dependency" }

        # Output must be fresh so a failed build can't reuse a prior executable.
        & dotnet publish $projectFile -c Release -r $Runtime --self-contained true -p:DebugType=None -p:DebugSymbols=false -o $publish
        if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed ($LASTEXITCODE)." }

        $archive = Join-Path $stage $dependency
        Invoke-WebRequest -Uri "https://github.com/XTLS/Xray-core/releases/download/$($lock.version)/$dependency" -OutFile $archive -TimeoutSec 120
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected) {
            throw "SHA-256 mismatch for $dependency"
        }
        $unpacked = Join-Path $stage 'xray'
        Expand-Archive -LiteralPath $archive -DestinationPath $unpacked
        Copy-Item -LiteralPath (Join-Path $unpacked 'xray.exe') -Destination (Join-Path $publish 'xray.exe')
        Copy-Item -LiteralPath (Join-Path $unpacked 'LICENSE') -Destination (Join-Path $publish 'Xray-LICENSE.txt')
        Copy-Item -LiteralPath (Join-Path $root 'THIRD_PARTY_NOTICES.md') -Destination $publish
        Compress-Archive -Path (Join-Path $publish '*') -DestinationPath $portable
    }

    & python (Join-Path $root 'scripts/release_assets.py') verify-portable $Runtime $portable
    if ($LASTEXITCODE -ne 0) { throw "Windows portable package verification failed ($LASTEXITCODE)." }

    if ($PSCmdlet.ParameterSetName -eq 'Portable') {
        # No SDK build or download: the validated archive is the entire installer payload.
        Expand-Archive -LiteralPath $portable -DestinationPath $publish
    }
    $appVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $publish 'DieCloud.dll'))
    if ($appVersion.FileVersion -ne "$version.0") {
        throw "Wrong DieCloud.dll version for $($Runtime): $($appVersion.FileVersion)"
    }

    $baseName = $spec.InstallerName
    $allowed = $spec.AllowedArchitectures
    & $compiler "/DMyAppVersion=$version" "/DMyDisplayVersion=$displayVersion" "/DPublishDir=$publish" "/DAllowedArchitectures=$allowed" "/O$out" "/F$baseName" (Join-Path $PSScriptRoot 'installer.iss')
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed ($LASTEXITCODE)." }
    $installer = Join-Path $out "$baseName.exe"
    if (-not (Get-RegularPackagingFile $installer)) {
        throw "Missing or empty installer for $Runtime"
    }
    $installerVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($installer)
    # Inno pads PE version resource strings with trailing ASCII spaces.
    $fileText = ([string] $installerVersion.FileVersion).TrimEnd([char]32)
    $productText = ([string] $installerVersion.ProductVersion).TrimEnd([char]32)
    if ($fileText -cne "$version.0" -or $productText -cne $displayVersion) {
        throw "Wrong installer version for $($Runtime): file $($installerVersion.FileVersion), product $($installerVersion.ProductVersion)"
    }

    New-Item -Path $target -ItemType Directory -Force | Out-Null
    Copy-Item -LiteralPath $portable, $installer -Destination $target -Force
    Write-Host "DieCloud $displayVersion packages ($Runtime): $target"
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
