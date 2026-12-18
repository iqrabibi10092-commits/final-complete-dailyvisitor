<#
.SYNOPSIS
  Safe in-place Android APK update workflow for Daily Visitor.

.DESCRIPTION
  - Never calls adb uninstall or pm clear.
  - Verifies the existing installed package is com.example.frontend_application.
  - Uses ONLY `adb install -r` to update in-place and preserve SQLite data.
  - Stops immediately on INSTALL_FAILED_USER_RESTRICTED or any other error.
#>

param(
    [string]$DeviceId = "45ofovbudezd9duc",
    [string]$ApkPath = (Join-Path $PSScriptRoot "build\app\outputs\flutter-apk\app-debug.apk"),
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
$PackageId = "com.example.frontend_application"

function Find-Adb {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $sdkAdb = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"
    if (Test-Path $sdkAdb) { return $sdkAdb }
    throw "adb.exe not found. Ensure Android SDK platform-tools is installed."
}

$adb = Find-Adb

# 1. Verify connected device
$devicesOut = & $adb devices
if (-not ($devicesOut -match "$DeviceId\s+device")) {
    throw "Physical phone '$DeviceId' is not connected in 'device' state. Output:`n$($devicesOut -join "`n")"
}

# 2. Verify existing package is com.example.frontend_application
$pkgCheck = & $adb -s $DeviceId shell pm list packages $PackageId
if (-not ($pkgCheck -match "package:$PackageId")) {
    throw "Package '$PackageId' is not currently installed on '$DeviceId'. Stopping without installing to prevent unexpected state."
}

Write-Host "Verified existing package '$PackageId' on '$DeviceId'."

# 3. Build debug APK if requested
if (-not $SkipBuild) {
    Push-Location $PSScriptRoot
    try {
        flutter build apk --debug --no-pub
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build apk failed with exit code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
    }
}

if (-not (Test-Path $ApkPath)) {
    throw "APK not found at '$ApkPath'."
}

# 4. Safe in-place update using adb install -r ONLY (never uninstall)
Write-Host "Installing '$ApkPath' in-place with 'adb install -r' (preserving SQLite data)..."
$installOut = & $adb -s $DeviceId install -r $ApkPath 2>&1
$exitCode = $LASTEXITCODE
$installText = ($installOut | Out-String).Trim()
Write-Host $installText

if ($exitCode -ne 0 -or $installText -match "Failure|INSTALL_FAILED_") {
    Write-Error "In-place install failed ($installText). Stopped immediately without uninstalling or clearing app data."
    exit 1
}

Write-Host "SUCCESS: In-place APK update completed. Existing SQLite database preserved."
