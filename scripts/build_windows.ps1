<#
.SYNOPSIS
  Build release Windows application and package it into dist/windows/.
.EXAMPLE
  .\scripts\build_windows.ps1
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Resolve-Path (Join-Path $ScriptDir "..")
Set-Location $RootDir

$VersionLine = Select-String -Path "pubspec.yaml" -Pattern "^version:\s*(.+)$" | Select-Object -First 1
$Version = if ($VersionLine) { $VersionLine.Matches[0].Groups[1].Value.Trim() } else { "1.0.0" }

$OutDir = Join-Path $RootDir "dist\windows"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Write-Host "[Windows] Fetching Flutter dependencies..."
flutter pub get
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "[Windows] Building release Windows application..."
flutter build windows --release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$ReleaseDir = Get-ChildItem -Path "build\windows" -Directory -Recurse |
  Where-Object { $_.FullName -match "runner\\Release$" } |
  Select-Object -First 1

if (-not $ReleaseDir) {
  throw "Could not locate Windows Release output directory under build\windows."
}

$Arch = if ([Environment]::Is64BitOperatingSystem) { "x64" } else { "x86" }
$ZipPath = Join-Path $OutDir "SynthBox-$Version-windows-$Arch.zip"
if (Test-Path $ZipPath) {
  Remove-Item $ZipPath -Force
}

Write-Host "[Windows] Packaging Release folder into $ZipPath..."
Compress-Archive -Path (Join-Path $ReleaseDir.FullName "*") -DestinationPath $ZipPath -CompressionLevel Optimal

Write-Host "[Windows] Build complete. Artifacts in ${OutDir}:"
Get-ChildItem -Path $OutDir | Format-Table Name, Length, LastWriteTime
