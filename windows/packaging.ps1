function Test-LocalPackagingPath {
    param([string] $Path)
    if (-not $Path -or -not [System.IO.Path]::IsPathFullyQualified($Path)) { return $false }
    # Do not discover compilers or read archives through UNC, provider or device paths.
    if ($IsWindows -and $Path -notmatch '^[a-zA-Z]:[\\/]') { return $false }
    return $true
}

function Get-RegularPackagingFile {
    param([string] $Path)
    if (-not (Test-LocalPackagingPath $Path)) { return }
    $file = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($file -isnot [System.IO.FileInfo] -or $file.Length -le 0 -or
        ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
    return $file
}

function Get-InnoPathCandidates {
    Get-Command ISCC.exe -CommandType Application -All -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Source }
}

function Get-InnoInstallRoots {
    $env:ProgramW6432
    $env:ProgramFiles
    ${env:ProgramFiles(x86)}
    $local = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData)
    if ($local) { Join-Path $local 'Programs' }
}

function Get-InnoDefaultCandidates {
    foreach ($root in @(Get-InnoInstallRoots)) {
        if (-not (Test-LocalPackagingPath $root)) { continue }
        # The x86 edition can include the " (32-bit)" suffix in per-user installations.
        $directories = Get-ChildItem -LiteralPath $root -Directory -Filter 'Inno Setup *' -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -match '^Inno Setup [0-9]{1,3}( \(32-bit\))?$' -and
                -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            } |
            Sort-Object -Property @{ Expression = { [int] ([regex]::Match($_.Name, '[0-9]+').Value) }; Descending = $true },
                @{ Expression = { $_.Name }; Descending = $false }
        foreach ($directory in $directories) { Join-Path $directory.FullName 'ISCC.exe' }
    }
}

function Get-InnoFileVersion {
    param([System.IO.FileInfo] $File)
    $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($File.FullName)
    return [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart)
}

# File version resources can be missing even on legitimate ISCC builds. In that case
# ask the real engine, but do not load the candidate DLL or run it until both files
# pass Windows Authenticode under the known publisher.
function Test-InnoVendorSignature {
    param([System.IO.FileInfo] $File)
    if (-not $IsWindows -or $null -eq $File) { return $false }
    $signature = Get-AuthenticodeSignature -LiteralPath $File.FullName
    if ($signature.Status -ne 'Valid' -or $null -eq $signature.SignerCertificate) { return $false }
    return $signature.SignerCertificate.GetNameInfo(
        [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false
    ) -ceq 'Pyrsys B.V.'
}

function Get-SignedInnoEngineVersion {
    param([System.IO.FileInfo] $File)
    if ($null -eq $File -or $File.Name -ine 'ISCC.exe' -or -not (Test-InnoVendorSignature $File)) { return }
    $engine = Get-RegularPackagingFile (Join-Path $File.DirectoryName 'ISCmplr.dll')
    if (-not (Test-InnoVendorSignature $engine)) { return }

    # This vendor option prints the engine version without reading or compiling a setup script.
    $start = [System.Diagnostics.ProcessStartInfo]::new($File.FullName)
    $start.WorkingDirectory = $File.DirectoryName
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add('--version')
    $child = [System.Diagnostics.Process]::Start($start)
    try {
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(15000)) {
            if (-not $child.HasExited) { $child.Kill($true) }
            return
        }
        if ($child.ExitCode -ne 0 -or -not $stdout.Wait(1000) -or -not $stderr.Wait(1000)) { return }
        $versionText = $stdout.GetAwaiter().GetResult().Trim()
        if ($versionText -match '\A[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\z') {
            return [version] $versionText
        }
    } finally { $child.Dispose() }
}

function Find-InnoCompiler {
    param([string] $CompilerPath)
    $candidates = if ($CompilerPath) { @($CompilerPath) } else { @((Get-InnoPathCandidates); (Get-InnoDefaultCandidates)) }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($candidate in $candidates) {
        $file = Get-RegularPackagingFile $candidate
        if (-not $file -or $file.Name -ine 'ISCC.exe' -or -not $seen.Add($file.FullName)) { continue }
        try {
            $version = Get-InnoFileVersion $file
            if ($null -eq $version -or $version.Major -eq 0) {
                $version = Get-SignedInnoEngineVersion $file
            }
        } catch { continue }
        if ($null -ne $version -and $version -ge [version] '6.3') { return $file.FullName }
    }
    if ($CompilerPath) {
        throw 'The specified -CompilerPath is not a regular, local Inno Setup 6.3+ ISCC.exe.'
    }
    throw 'Inno Setup 7 or 6.3+ is required. Install it in a standard directory, add ISCC.exe to PATH, or pass its full local path with -CompilerPath.'
}

function Get-DieCloudInstallerSpec {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('win-x64', 'win-arm64')]
        [string] $Runtime,
        [Parameter(Mandatory)]
        [ValidatePattern('^\d+\.\d+\.\d+$')]
        [string] $Version
    )
    $rid = $Runtime.ToLowerInvariant()
    $cpu = $rid.Substring(4)
    return @{
        InstallerName = "DieCloud-$Version-Setup-$cpu"
        PortableName = "DieCloud-$Version-windows-$cpu.zip"
        AllowedArchitectures = if ($rid -eq 'win-arm64') { 'arm64' } else { 'x64compatible and not arm64' }
    }
}

function Copy-VerifiedPortableArchive {
    param(
        [Parameter(Mandatory)][string] $Source,
        [Parameter(Mandatory)][string] $Destination,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-fA-F]{64}\z')][string] $ExpectedSha256
    )
    $archive = Get-RegularPackagingFile $Source
    if (-not $archive) { throw 'The portable ZIP must be a regular, local file.' }
    # Hash the private copy so extraction cannot read different input bytes.
    Copy-Item -LiteralPath $archive.FullName -Destination $Destination
    if ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -ne $ExpectedSha256) {
        throw "Pinned SHA-256 mismatch for $([System.IO.Path]::GetFileName($Destination))."
    }
}
