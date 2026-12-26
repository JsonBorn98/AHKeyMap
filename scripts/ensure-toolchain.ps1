param(
    [string]$ProjectRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$ManifestPath = "",
    [string]$CacheRoot = "",
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Ensure TLS 1.2 on Windows PowerShell 5.1
if ([Net.ServicePointManager]::SecurityProtocol -band [Net.SecurityProtocolType]::Tls12) {
    # already enabled
} else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
if (-not $ManifestPath) {
    $ManifestPath = Join-Path $PSScriptRoot "toolchain.json"
}
$ManifestPath = (Resolve-Path -LiteralPath $ManifestPath).Path

$manifest = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ahkVersion = [string]$manifest.autoHotkey.version
$ahk2ExeVersion = [string]$manifest.ahk2Exe.version

if (-not $ahkVersion -or -not $ahk2ExeVersion) {
    throw "Invalid toolchain manifest ($ManifestPath): autoHotkey.version and ahk2Exe.version are required."
}

if (-not $CacheRoot) {
    $CacheRoot = Join-Path $ProjectRoot ".ahk-toolchain"
}
$CacheRoot = [System.IO.Path]::GetFullPath($CacheRoot)
$toolchainKey = "ahk-$ahkVersion-ahk2exe-$ahk2ExeVersion"
$toolchainDir = Join-Path $CacheRoot $toolchainKey
$markerPath = Join-Path $toolchainDir ".ready.json"

function Get-CachedToolchain {
    param([string]$Dir)

    if (-not (Test-Path -LiteralPath $markerPath)) {
        return $null
    }

    try {
        $marker = Get-Content -LiteralPath $markerPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($marker.autoHotkeyVersion -ne $ahkVersion -or $marker.ahk2ExeVersion -ne $ahk2ExeVersion -or
            $marker.autoHotkeySha256 -ne $manifest.autoHotkey.sha256 -or $marker.ahk2ExeSha256 -ne $manifest.ahk2Exe.sha256) {
            return $null
        }
    } catch {
        return $null
    }

    $baseFile = Get-ChildItem -LiteralPath $Dir -Recurse -Filter "AutoHotkey64.exe" -File -ErrorAction SilentlyContinue | Select-Object -First 1
    $ahk2Exe = Get-ChildItem -LiteralPath $Dir -Recurse -Filter "Ahk2Exe.exe" -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $baseFile -or -not $ahk2Exe) {
        return $null
    }

    return [pscustomobject]@{
        Root              = $Dir
        Key               = $toolchainKey
        AutoHotkeyVersion = $ahkVersion
        Ahk2ExeVersion    = $ahk2ExeVersion
        AutoHotkeyExe     = $baseFile.FullName
        Ahk2Exe           = $ahk2Exe.FullName
    }
}

if (-not $Force) {
    $cached = Get-CachedToolchain -Dir $toolchainDir
    if ($cached) {
        return $cached
    }
}

if (-not (Test-Path -LiteralPath $CacheRoot)) {
    New-Item -ItemType Directory -Path $CacheRoot -Force | Out-Null
}

$stagingDir = Join-Path $CacheRoot ($toolchainKey + ".staging-" + [guid]::NewGuid().ToString("N"))
$downloadScript = Join-Path $PSScriptRoot "download-github-toolchain.ps1"

try {
    Write-Host "Bootstrapping pinned AutoHotkey toolchain ($toolchainKey) into $toolchainDir ..."
    $null = & $downloadScript -ManifestPath $ManifestPath -OutputRoot $stagingDir -SkipExport

    $baseFile = Get-ChildItem -LiteralPath $stagingDir -Recurse -Filter "AutoHotkey64.exe" -File | Select-Object -First 1
    $ahk2Exe = Get-ChildItem -LiteralPath $stagingDir -Recurse -Filter "Ahk2Exe.exe" -File | Select-Object -First 1
    if (-not $baseFile -or -not $ahk2Exe) {
        throw "Downloaded toolchain is incomplete in $stagingDir"
    }

    $markerData = [ordered]@{
        autoHotkeyVersion = $ahkVersion
        ahk2ExeVersion    = $ahk2ExeVersion
        autoHotkeySha256  = [string]$manifest.autoHotkey.sha256
        ahk2ExeSha256     = [string]$manifest.ahk2Exe.sha256
        bootstrappedAtUtc = (Get-Date).ToUniversalTime().ToString("o")
    }
    $markerJson = $markerData | ConvertTo-Json -Depth 4
    Set-Content -LiteralPath (Join-Path $stagingDir ".ready.json") -Value $markerJson -Encoding UTF8

    if (Test-Path -LiteralPath $toolchainDir) {
        Remove-Item -LiteralPath $toolchainDir -Recurse -Force
    }
    Move-Item -LiteralPath $stagingDir -Destination $toolchainDir
} catch {
    if (Test-Path -LiteralPath $stagingDir) {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw
}

$resolved = Get-CachedToolchain -Dir $toolchainDir
if (-not $resolved) {
    throw "Failed to verify bootstrapped toolchain in $toolchainDir"
}

return $resolved
