[CmdletBinding()]
param([switch] $ApprovedPortableInstall)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or
    $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or
    $env:RUNNER_ARCH -cne 'X64' -or
    [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -cne 'X64') {
    throw 'Compiler bootstrap is restricted to native x64 GitHub-hosted Windows jobs.'
}
. (Join-Path $PSScriptRoot 'packaging.ps1')

# Immutable upstream release. Local builds do not call this script.
$engineVersion = [version] '7.1.1'
$uri = 'https://github.com/jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe'
$approvedSha = '8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0'

function Test-ApprovedInnoCompiler {
    param([System.IO.FileInfo] $File)
    return (Get-SignedInnoEngineVersion $File) -eq $engineVersion
}

# Consider only standard install folders (not arbitrary PATH entries), and only the licensed version.
foreach ($candidate in @(Get-InnoDefaultCandidates)) {
    $preinstalled = Get-RegularPackagingFile $candidate
    if ($preinstalled -and (Test-ApprovedInnoCompiler $preinstalled)) {
        Write-Host "Using signed Inno Setup $engineVersion from the hosted runner image."
        return $preinstalled.FullName
    }
}
if (-not $ApprovedPortableInstall) {
    throw 'No signed Inno Setup 7.1.1 was preinstalled; portable installation was not opted into.'
}

if (-not (Test-LocalPackagingPath $env:RUNNER_TEMP) -or $env:RUNNER_TEMP -match '["\r\n]') {
    throw 'The hosted runner did not provide a usable local RUNNER_TEMP.'
}
$runnerTemp = Get-Item -LiteralPath $env:RUNNER_TEMP
if ($runnerTemp -isnot [System.IO.DirectoryInfo] -or
    ($runnerTemp.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
    throw 'Expected a non-reparse RUNNER_TEMP directory.'
}
$stage = Join-Path $runnerTemp.FullName ('diecloud-inno-711-' + [guid]::NewGuid().ToString('N'))
New-Item -Path $stage -ItemType Directory | Out-Null
$setupPath = Join-Path $stage 'innosetup-7.1.1-x64.exe'
$logPath = Join-Path $stage 'portable-setup.log'
$installPath = Join-Path $stage 'inno'

try {
    Invoke-WebRequest -Uri $uri -OutFile $setupPath -TimeoutSec 100 -MaximumRedirection 5
    $setup = Get-RegularPackagingFile $setupPath
    if ($null -eq $setup -or (Get-FileHash -LiteralPath $setupPath -Algorithm SHA256).Hash -ne $approvedSha) {
        throw 'Official Inno Setup 7.1.1 installer SHA-256 does not match the pinned release.'
    }
    if (-not (Test-InnoVendorSignature $setup)) {
        throw 'Inno Setup download did not have a Valid Authenticode signature from Pyrsys B.V.'
    }

    # Vendor isportable.iss: portable mode disables uninstall registration, icon setup and file association.
    # This invocation is opt-in for the documented license, bounded, and must stay under RUNNER_TEMP.
    $arguments = @('/PORTABLE=1', '/CURRENTUSER', '/SP-', '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART',
        ('/DIR="' + $installPath + '"'), ('/LOG="' + $logPath + '"'))
    $child = Start-Process -FilePath $setup.FullName -ArgumentList $arguments -WorkingDirectory $stage -PassThru
    try {
        if (-not $child.WaitForExit(120000)) {
            if (-not $child.HasExited) { $child.Kill($true) }
            throw 'Official Inno Setup portable installation timed out.'
        }
        if ($child.ExitCode -ne 0) {
            throw "Official Inno Setup portable installation exited with $($child.ExitCode)."
        }
    } finally { $child.Dispose() }

    $installed = Get-Item -LiteralPath $installPath
    if ($installed -isnot [System.IO.DirectoryInfo] -or
        ($installed.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw 'Inno Setup did not produce a regular portable installation directory.'
    }
    $compiler = Get-RegularPackagingFile (Join-Path $installed.FullName 'ISCC.exe')
    if (-not (Test-ApprovedInnoCompiler $compiler)) {
        throw 'Portable setup did not produce a signed Inno Setup 7.1.1 ISCC.exe.'
    }
    Write-Host "Using pinned and signed Inno Setup $engineVersion from RUNNER_TEMP."
    return $compiler.FullName
} catch {
    if (Test-Path -LiteralPath $logPath -PathType Leaf) {
        Write-Host 'Last lines from the official portable setup log:'
        Get-Content -LiteralPath $logPath -Tail 12 | Out-Host
    }
    throw
} finally {
    if (Test-Path -LiteralPath $setupPath -PathType Leaf) {
        Remove-Item -LiteralPath $setupPath -ErrorAction SilentlyContinue
    }
}
