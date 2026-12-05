<#
.SYNOPSIS
Build ARDM installers with the project's original electron-builder config
(pack/electron/package.json -> build.*), via the existing npm pack:* scripts.

.DESCRIPTION
Targets (multiple allowed):
  win    Windows nsis x64/arm64 + zip x64   (must run on Windows)
  win32  Windows nsis ia32                  (must run on Windows)
  mac    macOS dmg x64/arm64                (must run on macOS)
  linux  Linux AppImage x64/arm64           (must run on Linux)
Default target: the current platform.
Cross-OS releases are built by .github/workflows/build_*.yml; this script
refuses non-native targets instead of producing half-broken artifacts.
macOS signing/notarization: set CSC_LINK / CSC_KEY_PASSWORD / APPLEID /
APPLEID_PASSWORD before running (see pack/scripts/notarize.js).

.PARAMETER Target
One or more of win, win32, mac, linux. Defaults to the host platform.

.PARAMETER Install
Force `npm ci` even when node_modules exists.

.EXAMPLE
pwsh -File pack/bin/pack.ps1 -Target linux
pwsh -File pack/bin/pack.ps1 -Target win,win32 -Install
powershell -ExecutionPolicy Bypass -File pack/bin/pack.ps1 -Target mac
#>
[CmdletBinding()]
param(
  [ValidateSet('win', 'win32', 'mac', 'linux')]
  [string[]]$Target = @(),

  [switch]$Install
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Resolve-Path (Join-Path $PSScriptRoot '..' '..'))

$native = if ($env:OS -eq 'Windows_NT') { 'win' }
          elseif ($IsMacOS) { 'mac' }
          elseif ($IsLinux) { 'linux' }
          else { throw "unsupported platform" }

if (-not $Target -or $Target.Count -eq 0) { $Target = @($native) }

# fail fast on non-native targets, before any expensive step
foreach ($t in $Target) {
  $required = switch ($t) { 'win' { 'win' } 'win32' { 'win' } 'mac' { 'mac' } 'linux' { 'linux' } }
  if ($native -ne $required) {
    throw "target '$t' must be built on $required (host: $native); use CI for cross-OS releases"
  }
}

function Invoke-Native {
  param([string]$Exe, [string[]]$Argv)
  & $Exe @Argv
  if ($LASTEXITCODE -ne 0) { throw "$Exe $($Argv -join ' ') failed with exit code $LASTEXITCODE" }
}

if (-not (Get-Command node -ErrorAction SilentlyContinue)) { throw 'node not found (need >= 22.12)' }
$v = (& node -p 'process.versions.node') -split '\.'
if ([int]$v[0] -lt 22 -or ([int]$v[0] -eq 22 -and [int]$v[1] -lt 12)) {
  throw "node >= 22.12 required (found $(node -v))"
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) { throw 'npm not found' }

if ($Install -or -not (Test-Path node_modules)) {
  Write-Host '==> npm ci'
  Invoke-Native npm @('ci')
} else {
  Write-Host '==> node_modules present, skipping install (-Install to force npm ci)'
}

# Equivalent to `npm run pack:prepare`, but split so the copy step does not
# depend on `cp` being available inside npm's script shell (cmd.exe on Windows).
Write-Host '==> webpack production build'
Invoke-Native npm @('run', 'build')
New-Item -ItemType Directory -Force -Path dist | Out-Null
Copy-Item -Path 'pack/electron/*' -Destination 'dist/' -Recurse -Force

foreach ($t in $Target) {
  Write-Host "==> packing $t (npm run pack:$t)"
  Invoke-Native npm @('run', "pack:$t")
}

Write-Host '==> artifacts in dist/build-apps:'
Get-ChildItem dist/build-apps -File | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.Name }
