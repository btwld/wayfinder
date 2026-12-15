param([Parameter(Mandatory=$true)][string]$Archive)
$ErrorActionPreference = 'Stop'
$SourceArchive = (Resolve-Path $Archive).Path
$Workspace = Split-Path $PSScriptRoot -Parent
$TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('wayfinder install ' + [guid]::NewGuid().ToString('N'))
$OriginalPath = $env:PATH
$OriginalUserPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
$OriginalRoot = $env:WAYFINDER_INSTALL_ROOT
$OriginalData = $env:WAYFINDER_DATA_DIR
$OriginalVersion = $env:WAYFINDER_VERSION
$OriginalProfile = $env:USERPROFILE
New-Item -ItemType Directory $TestRoot | Out-Null
$env:USERPROFILE = Join-Path $TestRoot 'home'
$env:WAYFINDER_INSTALL_ROOT = Join-Path $TestRoot 'runtime'
$env:WAYFINDER_DATA_DIR = Join-Path $TestRoot 'data'
$env:WAYFINDER_VERSION = (
    Select-String -Path (Join-Path $Workspace 'packages/wayfinder_cli/pubspec.yaml') -Pattern '^version: (.+)$'
).Matches[0].Groups[1].Value
$env:PATH = (($env:PATH -split ';') | Where-Object {
    $_ -and -not (Test-Path (Join-Path $_ 'dart.exe')) -and -not (Test-Path (Join-Path $_ 'dart.bat'))
}) -join ';'
if (Get-Command dart -ErrorAction SilentlyContinue) { throw 'Probe PATH must not contain Dart.' }
$DownloadState = @{ Corrupt = $false }
function Invoke-WebRequest {
    param([string]$Uri, [string]$OutFile, [switch]$UseBasicParsing)
    if ($Uri.EndsWith('.sha256')) {
        if ($DownloadState.Corrupt) { Set-Content $OutFile (('0' * 64) + '  wayfinder-windows-x64.tar.gz') }
        else { Copy-Item ($SourceArchive + '.sha256') $OutFile }
    } else { Copy-Item $SourceArchive $OutFile }
}
try {
    & (Join-Path $PSScriptRoot 'install.ps1')
    $InstalledBin = (Get-Content (Join-Path $env:WAYFINDER_INSTALL_ROOT 'installed-bin.txt') -Raw).Trim()
    foreach ($Base in @('.claude', '.agents')) {
        if (-not (Test-Path (Join-Path $env:USERPROFILE "$Base/skills/use-wayfinder/SKILL.md"))) {
            throw "Skills were not installed for $Base."
        }
    }
    $Corpus = Join-Path $Workspace 'packages/wayfinder_cli/test/fixtures/knowledge'
    $Result = & (Join-Path $InstalledBin 'wayfinder.exe') index $Corpus --output=json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $Result.embeddedChunks -le 0) { throw 'Initial indexing failed.' }
    & (Join-Path $InstalledBin 'wayfinder.exe') search $Corpus password --output=json | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Installed search failed.' }
    Remove-Item (Join-Path (Split-Path $InstalledBin -Parent) 'models/embedding.gguf')
    & (Join-Path $PSScriptRoot 'install.ps1')
    $InstalledBin = (Get-Content (Join-Path $env:WAYFINDER_INSTALL_ROOT 'installed-bin.txt') -Raw).Trim()
    $Result = & (Join-Path $InstalledBin 'wayfinder.exe') index $Corpus --output=json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $Result.embeddedChunks -ne 0) { throw 'Repair did not preserve the index.' }
    $DownloadState.Corrupt = $true
    $Rejected = $false
    try { & (Join-Path $PSScriptRoot 'install.ps1') } catch {
        if ($_.Exception.Message -notlike '*checksum mismatch*') { throw }
        $Rejected = $true
    }
    if (-not $Rejected) { throw 'Corrupted download was accepted.' }
    if ((Get-Content (Join-Path $env:WAYFINDER_INSTALL_ROOT 'installed-bin.txt') -Raw).Trim() -ne $InstalledBin) {
        throw 'Failed installation changed the current runtime.'
    }
    $OlderBin = $InstalledBin
    # The #98 session, end to end: an architecture probe that returns nothing
    # must still install. A .NET static property cannot be shadowed the way
    # Invoke-WebRequest is above, so this runs a copy of the installer with that
    # probe emptied, and asserts the substitution matched so it cannot pass
    # vacuously. tool/test_install_arch.ps1 covers the refusals without a bundle.
    $DownloadState.Corrupt = $false
    $ProbeExpression = '[string][System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture'
    $InstallerSource = Get-Content (Join-Path $PSScriptRoot 'install.ps1') -Raw
    if (-not $InstallerSource.Contains($ProbeExpression)) {
        throw 'install.ps1 no longer probes the architecture.'
    }
    $EmptyProbeInstaller = Join-Path $TestRoot 'install-empty-probe.ps1'
    Set-Content $EmptyProbeInstaller $InstallerSource.Replace($ProbeExpression, "''") -Encoding UTF8
    & $EmptyProbeInstaller
    $InstalledBin = (Get-Content (Join-Path $env:WAYFINDER_INSTALL_ROOT 'installed-bin.txt') -Raw).Trim()
    $Result = & (Join-Path $InstalledBin 'wayfinder.exe') index $Corpus --output=json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $null -eq $Result) { throw 'Install with an empty architecture probe failed.' }
    # Keep the second complete runtime alive while another repair takes it
    # out of the active/previous pair. Wait for initialize to prove the
    # executable is running with its lifetime lease.
    $Start = New-Object System.Diagnostics.ProcessStartInfo
    $Start.FileName = Join-Path $OlderBin 'wayfinder.exe'
    $Start.Arguments = 'mcp'
    $Start.WorkingDirectory = $TestRoot
    $Start.UseShellExecute = $false
    $Start.RedirectStandardInput = $true
    $Start.RedirectStandardOutput = $true
    $Server = [System.Diagnostics.Process]::Start($Start)
    try {
        $Server.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"native-probe","version":"1"}}}')
        $Reply = $Server.StandardOutput.ReadLineAsync()
        if (-not $Reply.Wait(30000) -or ($Reply.Result | ConvertFrom-Json).result.serverInfo.name -ne 'wayfinder') {
            throw 'The older MCP server did not start.'
        }
        & (Join-Path $PSScriptRoot 'install.ps1')
        $ActiveBin = (Get-Content (Join-Path $env:WAYFINDER_INSTALL_ROOT 'installed-bin.txt') -Raw).Trim()
        $Active = Join-Path $ActiveBin 'wayfinder.exe'
        $Report = & $Active cleanup --dry-run | Out-String
        if ($LASTEXITCODE -ne 0 -or $Report -notlike '*runtime is busy*') {
            throw "Cleanup did not preserve the running MCP runtime: $Report"
        }
    } finally {
        $Server.StandardInput.Close()
        if (-not $Server.WaitForExit(30000)) { $Server.Kill() }
        $Server.Dispose()
    }

    $Obsolete = Split-Path $OlderBin -Parent
    $Unrelated = New-Item -ItemType Directory (Join-Path $TestRoot 'unrelated')
    $Junction = New-Item -ItemType Junction (Join-Path $Obsolete 'redirect') -Target $Unrelated.FullName
    try {
        $Report = & $Active cleanup --dry-run | Out-String
        if ($LASTEXITCODE -ne 0 -or $Report -notlike '*redirected runtime contents*') {
            throw "Cleanup did not skip a junction: $Report"
        }
    } finally {
        $Junction.Delete()
    }
    $Preview = & $Active cleanup --dry-run | Out-String
    if ($LASTEXITCODE -ne 0 -or -not $Preview.Contains("Would remove ${Obsolete}:") -or
        -not (Test-Path $Obsolete)) {
        throw "Unexpected cleanup preview: $Preview"
    }
    $Applied = & $Active cleanup | Out-String
    if ($LASTEXITCODE -ne 0 -or -not $Applied.Contains("Removed $Obsolete (") -or
        (Test-Path $Obsolete) -or -not (Test-Path $InstalledBin) -or
        -not (Test-Path $Active)) {
        throw "Unexpected cleanup result: $Applied"
    }
    $Again = & $Active cleanup | Out-String
    if ($LASTEXITCODE -ne 0 -or $Again -notlike '*Reclaimed bytes: 0.*') {
        throw "Repeated cleanup made changes: $Again"
    }
    Write-Host 'PASS: no-Dart Windows install, quoted paths, retrieval, repair, index reuse, corrupt download refusal, empty architecture probe, busy MCP, junction safety and preview parity.'
} finally {
    [Environment]::SetEnvironmentVariable('PATH', $OriginalUserPath, 'User')
    $env:PATH = $OriginalPath
    $env:WAYFINDER_INSTALL_ROOT = $OriginalRoot
    $env:WAYFINDER_DATA_DIR = $OriginalData
    $env:WAYFINDER_VERSION = $OriginalVersion
    $env:USERPROFILE = $OriginalProfile
    Remove-Item $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}
