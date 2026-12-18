<#
.SYNOPSIS
  Single Database Manager for Daily Visitor SQLite (daily_visitor.db).

.DESCRIPTION
  - Safely pulls live daily_visitor.db (+ -wal/-shm) from connected Android phone.
  - Checkpoints WAL safely on the local snapshot before querying.
  - Executes database_viewer\database_queries.sql via sqlite3.exe and prints
    readable table results directly in the VS Code Terminal.
  - Detects INSERT/UPDATE/DELETE/DROP/ALTER statements and requires explicit
    confirmation before modifying the snapshot or pushing to the live phone.
#>

param(
    [string]$DeviceId = "",
    [string]$QueryFile = (Join-Path $PSScriptRoot "database_queries.sql"),
    [switch]$SnapshotOnly,
    [switch]$PushToPhone
)

$ErrorActionPreference = "Stop"
$PackageId = "com.example.frontend_application"
$SnapshotDb = Join-Path $PSScriptRoot "daily_visitor.db"

function Find-Exe {
    param([string]$Name, [string]$SdkFallback)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    if ($SdkFallback -and (Test-Path $SdkFallback)) { return $SdkFallback }
    return $null
}

function Test-SqliteHeader {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $false }
    if ((Get-Item $Path).Length -lt 100) { return $false }
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $buf = New-Object byte[] 16
        $read = $fs.Read($buf, 0, 16)
        if ($read -lt 16) { return $false }
        return [System.Text.Encoding]::ASCII.GetString($buf).StartsWith("SQLite format 3")
    } finally {
        $fs.Dispose()
    }
}

$Adb = Find-Exe "adb" (Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe")
$SqliteExe = Find-Exe "sqlite3" (Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\sqlite3.exe")

if (-not $SqliteExe) {
    throw "sqlite3.exe not found. Ensure Android SDK platform-tools is installed."
}
if (-not (Test-Path $QueryFile)) {
    throw "Query file not found: $QueryFile"
}

# 1. Resolve connected device & pull live DB unless -SnapshotOnly
$UsingLivePhone = $false
if (-not $SnapshotOnly -and $Adb) {
    $devicesRaw = & $Adb devices 2>&1
    $onlineDevices = @($devicesRaw | Select-String "^\S+\s+device$" | ForEach-Object { ($_ -split "\s+")[0] })
    if (-not $DeviceId -and $onlineDevices.Count -gt 0) {
        $DeviceId = $onlineDevices[0]
    }
    if ($DeviceId -and ($onlineDevices -contains $DeviceId)) {
        $remoteCheck = & $Adb -s $DeviceId shell "run-as $PackageId ls app_flutter/daily_visitor.db" 2>&1
        if ($LASTEXITCODE -eq 0 -and ($remoteCheck -match "daily_visitor\.db")) {
            $tmpDb = "$SnapshotDb.tmp"
            cmd /c "`"$Adb`" -s $DeviceId exec-out run-as $PackageId cat app_flutter/daily_visitor.db > `"$tmpDb`""
            if (Test-SqliteHeader $tmpDb) {
                Move-Item -Path $tmpDb -Destination $SnapshotDb -Force
                foreach ($suffix in @("-wal", "-shm")) {
                    $remoteSide = & $Adb -s $DeviceId shell "run-as $PackageId ls app_flutter/daily_visitor.db$suffix" 2>&1
                    if ($LASTEXITCODE -eq 0 -and ($remoteSide -match "daily_visitor\.db$suffix")) {
                        cmd /c "`"$Adb`" -s $DeviceId exec-out run-as $PackageId cat app_flutter/daily_visitor.db$suffix > `"$SnapshotDb$suffix`""
                    } else {
                        Remove-Item "$SnapshotDb$suffix" -Force -ErrorAction SilentlyContinue
                    }
                }
                # Safely fold WAL into main snapshot file
                & $SqliteExe $SnapshotDb "PRAGMA wal_checkpoint(TRUNCATE);" | Out-Null
                $UsingLivePhone = $true
            } else {
                Remove-Item $tmpDb -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

if (-not (Test-Path $SnapshotDb) -or -not (Test-SqliteHeader $SnapshotDb)) {
    throw "No valid SQLite database found at $SnapshotDb. Open the app on your phone first and retry."
}

if ($UsingLivePhone) {
    Write-Host "[LIVE PHONE SYNCED] Pulled latest daily_visitor.db from $DeviceId -> $SnapshotDb" -ForegroundColor Green
} else {
    Write-Host "[SNAPSHOT MODE] Querying local snapshot $SnapshotDb (phone not synced or -SnapshotOnly set)" -ForegroundColor Yellow
}

# 2. Scan SQL for write statements (ignoring comments)
$rawSql = Get-Content -Path $QueryFile -Raw
$noLineComments = [regex]::Replace($rawSql, "--[^\r\n]*", "")
$cleanSql = [regex]::Replace($noLineComments, "/\*[\s\S]*?\*/", "")
$hasWriteOps = $cleanSql -match "(?i)\b(INSERT|UPDATE|DELETE|DROP|ALTER|REPLACE|TRUNCATE)\b"

if ($hasWriteOps) {
    Write-Host "`nWARNING: Write query detected (INSERT / UPDATE / DELETE / DDL) in $QueryFile." -ForegroundColor Red
    if ($PushToPhone) {
        if (-not $UsingLivePhone) {
            throw "Cannot push write changes to phone because live phone DB was not pulled."
        }
        $confirm = Read-Host "Type YES to apply these changes to the LIVE phone database ($DeviceId)"
        if ($confirm -ne "YES") {
            Write-Host "Cancelled. Live phone database was NOT modified." -ForegroundColor Yellow
            exit 0
        }
        $backupBeforeWrite = "$SnapshotDb.pre_write_$(Get-Date -Format 'yyyyMMdd_HHmmss').bak"
        Copy-Item -Path $SnapshotDb -Destination $backupBeforeWrite -Force
        Write-Host "Created safety backup: $backupBeforeWrite" -ForegroundColor Cyan
    } else {
        $confirm = Read-Host "Type YES to run write queries on the local snapshot ONLY (phone DB stays untouched)"
        if ($confirm -ne "YES") {
            Write-Host "Cancelled. No database was modified." -ForegroundColor Yellow
            exit 0
        }
    }
}

# 3. Execute database_queries.sql in readable table format in Terminal
Write-Host "`n=== SQL QUERY OUTPUT ($QueryFile) ===" -ForegroundColor Cyan
$sqlPathForDotRead = $QueryFile -replace '\\', '/'
& $SqliteExe -header -column $SnapshotDb ".read `"$sqlPathForDotRead`""
if ($LASTEXITCODE -ne 0) {
    throw "sqlite3 failed with exit code $LASTEXITCODE."
}

# 4. If confirmed -PushToPhone write occurred, verify integrity and push back safely
if ($hasWriteOps -and $PushToPhone -and $UsingLivePhone) {
    & $SqliteExe $SnapshotDb "PRAGMA wal_checkpoint(TRUNCATE);" | Out-Null
    $integrity = (& $SqliteExe $SnapshotDb "PRAGMA integrity_check;").Trim()
    if ($integrity -ne "ok") {
        throw "Integrity check failed ($integrity). Aborting push to phone!"
    }
    & $Adb -s $DeviceId shell am force-stop $PackageId | Out-Null
    cmd /c "`"$Adb`" -s $DeviceId shell `"run-as $PackageId sh -c 'cat > app_flutter/daily_visitor.db'`" < `"$SnapshotDb`""
    & $Adb -s $DeviceId shell "run-as $PackageId rm -f app_flutter/daily_visitor.db-wal app_flutter/daily_visitor.db-shm" | Out-Null
    Write-Host "SUCCESS: Changes applied and verified on live phone database." -ForegroundColor Green
}
