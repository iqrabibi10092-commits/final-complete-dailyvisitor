<#
.SYNOPSIS
  Refreshes database_viewer\daily_visitor.db from the actual running Daily Visitor app
  (Android device/emulator via ADB, or Windows Desktop Documents folder).

.NOTES
  Does NOT create dummy data or an empty database file.
#>

$ErrorActionPreference = "Stop"
$PackageId = "com.example.frontend_application"
$TargetDb = Join-Path $PSScriptRoot "daily_visitor.db"
$WindowsDb = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "daily_visitor.db"

function Copy-WithWal {
    param([string]$SourceDb, [string]$DestDb)
    Copy-Item -Path $SourceDb -Destination $DestDb -Force
    foreach ($suffix in @("-wal", "-shm")) {
        $srcExtra = "$SourceDb$suffix"
        $dstExtra = "$DestDb$suffix"
        if (Test-Path $srcExtra) {
            Copy-Item -Path $srcExtra -Destination $dstExtra -Force
        } elseif (Test-Path $dstExtra) {
            Remove-Item -Path $dstExtra -Force
        }
    }
}

# 1. Try connected Android emulator / device first
$adbCmd = Get-Command adb -ErrorAction SilentlyContinue
if ($adbCmd) {
    $devices = & adb devices 2>$null | Select-String "^\S+\s+device$"
    if ($devices) {
        Write-Host "Android device detected. Pulling live daily_visitor.db from $PackageId..." -ForegroundColor Cyan
        $tempDb = "$TargetDb.tmp"
        & cmd /c "adb exec-out run-as $PackageId cat app_flutter/daily_visitor.db > `"$tempDb`""
        if ($LASTEXITCODE -eq 0 -and (Test-Path $tempDb) -and ((Get-Item $tempDb).Length -gt 0)) {
            Move-Item -Path $tempDb -Destination $TargetDb -Force
            # Also pull WAL/SHM if present
            foreach ($suffix in @("-wal", "-shm")) {
                $tempExtra = "$TargetDb$suffix.tmp"
                & cmd /c "adb exec-out run-as $PackageId cat app_flutter/daily_visitor.db$suffix > `"$tempExtra`" 2>nul"
                if ($LASTEXITCODE -eq 0 -and (Test-Path $tempExtra) -and ((Get-Item $tempExtra).Length -gt 0)) {
                    Move-Item -Path $tempExtra -Destination "$TargetDb$suffix" -Force
                } elseif (Test-Path $tempExtra) {
                    Remove-Item -Path $tempExtra -Force
                }
            }
            Write-Host "Successfully refreshed live Android database -> $TargetDb" -ForegroundColor Green
            Write-Host "In VS Code: Run 'SQLite: Refresh' in the SQLITE EXPLORER panel." -ForegroundColor Yellow
            exit 0
        } else {
            if (Test-Path $tempDb) { Remove-Item -Path $tempDb -Force }
            Write-Host "Could not pull from Android app_flutter/daily_visitor.db (make sure the app has been launched at least once in debug mode)." -ForegroundColor Yellow
        }
    }
}

# 2. Fallback: Check Windows desktop app Documents folder
if (Test-Path $WindowsDb) {
    Write-Host "Found live Windows app database at $WindowsDb" -ForegroundColor Cyan
    Copy-WithWal -SourceDb $WindowsDb -DestDb $TargetDb
    Write-Host "Copied to $TargetDb (or open $WindowsDb directly in VS Code)." -ForegroundColor Green
    exit 0
}

Write-Host ""
Write-Host "No live daily_visitor.db found yet!" -ForegroundColor Red
Write-Host "The database is created automatically the first time you run the Flutter app:" -ForegroundColor White
Write-Host "  1. Launch Daily Visitor on Android (flutter run) or Windows (flutter run -d windows)." -ForegroundColor White
Write-Host "  2. Once the app opens, LocalDatabaseManager creates daily_visitor.db and seeds Services/SubService/AppSettings." -ForegroundColor White
Write-Host "  3. Re-run this script: .\database_viewer\refresh_db.ps1" -ForegroundColor White
exit 1
