<#
.SYNOPSIS
  Build release Android artifacts (APK and AAB) on Windows and copy them to dist/android/.
.EXAMPLE
  .\scripts\build_android.ps1
  .\scripts\build_android.ps1 -SplitAbi
  .\scripts\build_android.ps1 -ApkOnly
  .\scripts\build_android.ps1 -AabOnly
#>

param(
  [switch]$SplitAbi,
  [switch]$AabOnly,
  [switch]$ApkOnly
)

$ErrorActionPreference = "Stop"

if ($AabOnly -and $ApkOnly) {
  throw "Cannot specify both -AabOnly and -ApkOnly."
}

$BuildApk = -not $AabOnly
$BuildAab = -not $ApkOnly

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Resolve-Path (Join-Path $ScriptDir "..")
Set-Location $RootDir

$VersionLine = Select-String -Path "pubspec.yaml" -Pattern "^version:\s*(.+)$" | Select-Object -First 1
$Version = if ($VersionLine) { $VersionLine.Matches[0].Groups[1].Value.Trim() } else { "1.0.0" }

$OutDir = Join-Path $RootDir "dist\android"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Write-Host "[Android] Fetching Flutter dependencies..."
flutter pub get
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($BuildApk) {
  if ($SplitAbi) {
    Write-Host "[Android] Building split-per-abi release APKs..."
    flutter build apk --release --split-per-abi
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $Apks = Get-ChildItem -Path "build\app\outputs\flutter-apk\app-*-release.apk"
    foreach ($Apk in $Apks) {
      if ($Apk.Name -match "^app-(.+)-release\.apk$") {
        $Abi = $Matches[1]
        Copy-Item -Path $Apk.FullName -Destination (Join-Path $OutDir "SynthBox-$Version-android-$Abi.apk") -Force
      }
    }
  } else {
    Write-Host "[Android] Building universal release APK..."
    flutter build apk --release
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    Copy-Item -Path "build\app\outputs\flutter-apk\app-release.apk" `
      -Destination (Join-Path $OutDir "SynthBox-$Version-android-universal.apk") -Force
  }
}

if ($BuildAab) {
  Write-Host "[Android] Building release App Bundle (AAB)..."
  flutter build appbundle --release
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

  Copy-Item -Path "build\app\outputs\bundle\release\app-release.aab" `
    -Destination (Join-Path $OutDir "SynthBox-$Version-android.aab") -Force
}

Write-Host "[Android] Build complete. Artifacts in ${OutDir}:"
Get-ChildItem -Path $OutDir | Format-Table Name, Length, LastWriteTime
