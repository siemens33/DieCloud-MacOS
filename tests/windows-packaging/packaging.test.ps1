$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
. (Join-Path $root 'windows/packaging.ps1')

function Assert-Equal {
    param($Actual, $Expected, [string] $Message)
    if ($Actual -cne $Expected) { throw "$($Message): expected '$Expected', got '$Actual'" }
}

function Assert-Error {
    param([scriptblock] $Action, [string] $Message)
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -like "*$Message*") { return }
        throw
    }
    throw "Expected an error containing: $Message"
}

$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("diecloud-inno-fixtures-" + [guid]::NewGuid().ToString('N'))
New-Item -Path $stage -ItemType Directory | Out-Null
try {
    $programs = Join-Path $stage 'Programs'
    $defaults = Join-Path $stage 'Program Files'
    $legacy = Join-Path $stage 'Old compiler on PATH'
    $custom = Join-Path $stage 'Official portable compiler'
    $desktopVersions = @(
        @{ Root = $defaults; Name = 'Inno Setup 6'; Version = '6.3.0' }
        @{ Root = $defaults; Name = 'Inno Setup 7'; Version = '7.1.1' }
        @{ Root = $programs; Name = 'Inno Setup 7 (32-bit)'; Version = '7.1.1' }
        @{ Root = $stage; Name = 'Old compiler on PATH'; Version = '6.2.2' }
        @{ Root = $stage; Name = 'Official portable compiler'; Version = '7.1.1' }
    )
    foreach ($candidate in $desktopVersions) {
        $directory = Join-Path $candidate.Root $candidate.Name
        New-Item -Path $directory -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $directory 'ISCC.exe') -Value $candidate.Version
    }

    # These are text fixtures. Never run them as executables.
    $script:PathCandidates = @(Join-Path $legacy 'ISCC.exe')
    $script:InstallRoots = @($defaults, $programs)
    function Get-InnoPathCandidates { $script:PathCandidates }
    function Get-InnoInstallRoots { $script:InstallRoots }
    function Get-InnoFileVersion { param([System.IO.FileInfo] $File) return [version] (Get-Content -LiteralPath $File.FullName) }

    $six = Join-Path $defaults 'Inno Setup 6/ISCC.exe'
    $seven = Join-Path $defaults 'Inno Setup 7/ISCC.exe'
    $perUser = Join-Path $programs 'Inno Setup 7 (32-bit)/ISCC.exe'
    $portable = Join-Path $custom 'ISCC.exe'
    Assert-Equal (Find-InnoCompiler) $seven 'Ignore too-old PATH; prefer Inno 7 default over 6'
    $script:PathCandidates = @($six, $portable)
    Assert-Equal (Find-InnoCompiler) $six 'Honor eligible PATH including minimum 6.3'
    Assert-Equal (Find-InnoCompiler -CompilerPath $portable) $portable 'Honor an explicit official portable compiler'
    Assert-Error { Find-InnoCompiler -CompilerPath (Join-Path $legacy 'ISCC.exe') } 'not a regular, local'
    Assert-Error { Find-InnoCompiler -CompilerPath $legacy } 'not a regular, local'
    Assert-Error { Find-InnoCompiler -CompilerPath 'ISCC.exe' } 'not a regular, local'
    $script:PathCandidates = @()
    $script:InstallRoots = @($programs)
    Assert-Equal (Find-InnoCompiler) $perUser 'Accept the per-user 32-bit edition directory'
    if (-not $IsWindows) {
        $linkDirectory = Join-Path $stage 'Linked compiler'
        New-Item -Path $linkDirectory -ItemType Directory | Out-Null
        $link = Join-Path $linkDirectory 'ISCC.exe'
        New-Item -Path $link -ItemType SymbolicLink -Target $portable | Out-Null
        Assert-Error { Find-InnoCompiler -CompilerPath $link } 'not a regular, local'
        Assert-Error {
            & (Join-Path $root 'windows/build.ps1') -Runtime win-arm64 -PortableArchive $portable -PortableSha256 ('0' * 64)
        } 'Run the packaging script in PowerShell 7 on Windows'
    }

    $x64 = Get-DieCloudInstallerSpec win-x64
    $arm = Get-DieCloudInstallerSpec WIN-ARM64
    Assert-Equal $x64.InstallerName 'DieCloud-Windows-Setup-win-x64' 'x64 installer name'
    Assert-Equal $x64.PortableName 'DieCloud-Windows-Portable-win-x64.zip' 'x64 portable name'
    Assert-Equal $x64.AllowedArchitectures 'x64compatible and not arm64' 'x64 installer guard'
    Assert-Equal $arm.InstallerName 'DieCloud-Windows-Setup-win-arm64' 'ARM64 installer name'
    Assert-Equal $arm.PortableName 'DieCloud-Windows-Portable-win-arm64.zip' 'ARM64 portable name'
    Assert-Equal $arm.AllowedArchitectures 'arm64' 'ARM64 installer guard'
    $iss = Get-Content -LiteralPath (Join-Path $root 'windows/installer.iss') -Raw
    foreach ($line in 'AppVersion={#MyDisplayVersion}', 'VersionInfoVersion={#MyAppVersion}.0',
            'VersionInfoProductTextVersion={#MyDisplayVersion}', 'ArchitecturesAllowed={#AllowedArchitectures}') {
        if ($iss -notmatch ('(?m)^' + [regex]::Escape($line) + '\r?$')) {
            throw "Installer metadata is missing $line"
        }
    }
    $zip = Join-Path $stage 'reviewed.zip'
    $copy = Join-Path $stage 'private-copy.zip'
    Set-Content -LiteralPath $zip -Value 'inert bytes for the copy/digest fixture'
    $expected = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    Copy-VerifiedPortableArchive -Source $zip -Destination $copy -ExpectedSha256 $expected
    Assert-Equal (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash $expected 'Private copy matches pinned archive bytes'
    Set-Content -LiteralPath $zip -Value 'changed source fixture'
    Assert-Error { Copy-VerifiedPortableArchive -Source $zip -Destination $copy -ExpectedSha256 $expected } 'Pinned SHA-256 mismatch'
    Write-Output 'Windows compiler discovery, entry-point guard, RID mapping and private-copy digest fixtures passed.'
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
