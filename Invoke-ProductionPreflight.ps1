<#
.SYNOPSIS
    v2.0 Production preflight: tests SQL connectivity in parallel and writes
    a validated server list. Does NOT mutate any settings files.
#>
[CmdletBinding()]
param(
    [string]$FrameworkRoot            = 'C:\temp\Phase1_RunID_Framework',
    [string]$ServerListFile           = 'C:\temp\PatchingServers.txt',
    [string]$ValidatedServerListFile  = 'C:\temp\PatchingServers.Validated.txt',
    [string]$PatchBatchId             = 'SMOKE-PREFLIGHT',
    [switch]$RunFrameworkSmoke,
    [int]$MaxParallelConnects         = 10
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Message, [string]$Color = 'Cyan')
    Write-Host ''
    Write-Host "== $Message ==" -ForegroundColor $Color
}

function Import-SqlServerModule {
    Write-Step 'Checking SqlServer PowerShell module'
    foreach ($path in @(
        'C:\Program Files\WindowsPowerShell\Modules\SqlServer',
        "$env:USERPROFILE\Documents\WindowsPowerShell\Modules\SqlServer"
    )) {
        if (Test-Path -Path $path) {
            Write-Host "Unblocking module files in: $path"
            Get-ChildItem -Path $path -Recurse -File |
                ForEach-Object { try { Unblock-File -Path $_.FullName } catch { } }
        }
    }
    Import-Module SqlServer -Force -ErrorAction Stop
    $cmd = Get-Command Invoke-Sqlcmd -ErrorAction Stop
    Write-Host "Invoke-Sqlcmd found: $($cmd.Source)" -ForegroundColor Green
}

function Test-SqlInstance {
    param([Parameter(Mandatory)][string]$ServerInstance)
    try {
        $row = Invoke-Sqlcmd `
            -ServerInstance       $ServerInstance `
            -Database             'master' `
            -Query                "SELECT @@SERVERNAME AS ServerName, CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS ProductVersion;" `
            -ConnectionTimeout    5 `
            -QueryTimeout         15 `
            -TrustServerCertificate `
            -ErrorAction          Stop

        [pscustomobject]@{
            InputName      = $ServerInstance
            Status         = 'PASS'
            ServerName     = $row.ServerName
            ProductVersion = $row.ProductVersion
            Error          = $null
        }
    }
    catch {
        [pscustomobject]@{
            InputName      = $ServerInstance
            Status         = 'FAIL'
            ServerName     = $null
            ProductVersion = $null
            Error          = $_.Exception.Message
        }
    }
}

# ── Start ─────────────────────────────────────────────────────────────────────
Write-Step 'SQL patch validation v2.0 production preflight started'

if (-not (Test-Path -Path $ServerListFile -PathType Leaf)) {
    throw "Server list file not found: $ServerListFile"
}

Import-SqlServerModule

Write-Step 'Reading server list'
$servers = Get-Content -Path $ServerListFile |
    ForEach-Object { $_.Trim() } |
    Where-Object   { $_ -and -not $_.StartsWith('#') } |
    Select-Object  -Unique

if (-not $servers) { throw "No servers found in $ServerListFile" }
Write-Host "Servers found: $($servers.Count)"

# ── Parallel SQL connectivity test ───────────────────────────────────────────
Write-Step "Testing SQL connectivity (parallel, max $MaxParallelConnects concurrent)"

$results = $servers | ForEach-Object -Parallel {
    $srv = $_

    # Invoke-Sqlcmd must be available; import if not already loaded.
    if (-not (Get-Command Invoke-Sqlcmd -ErrorAction SilentlyContinue)) {
        Import-Module SqlServer -ErrorAction SilentlyContinue
    }

    try {
        $row = Invoke-Sqlcmd `
            -ServerInstance       $srv `
            -Database             'master' `
            -Query                "SELECT @@SERVERNAME AS ServerName, CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS ProductVersion;" `
            -ConnectionTimeout    5 `
            -QueryTimeout         15 `
            -TrustServerCertificate `
            -ErrorAction          Stop

        [pscustomobject]@{ InputName=$srv; Status='PASS'; ServerName=$row.ServerName; ProductVersion=$row.ProductVersion; Error=$null }
    }
    catch {
        [pscustomobject]@{ InputName=$srv; Status='FAIL'; ServerName=$null; ProductVersion=$null; Error=$_.Exception.Message }
    }
} -ThrottleLimit $MaxParallelConnects

$results | Format-Table InputName, Status, ServerName, ProductVersion -AutoSize

$passed = @($results | Where-Object { $_.Status -eq 'PASS' })
$failed = @($results | Where-Object { $_.Status -eq 'FAIL' })

# ── Write validated server list ───────────────────────────────────────────────
Write-Step 'Writing validated server list'
if ($passed.Count -gt 0) {
    $folder = Split-Path -Path $ValidatedServerListFile -Parent
    if ($folder -and -not (Test-Path -Path $folder -PathType Container)) {
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
    }
    $passed.InputName | Set-Content -Path $ValidatedServerListFile -Encoding ascii
    Write-Host "Validated server list written to: $ValidatedServerListFile  ($($passed.Count) servers)" -ForegroundColor Green
}
else {
    Write-Host 'No SQL instances passed connectivity. Do not run validation yet.' -ForegroundColor Red
}

if ($failed.Count -gt 0) {
    Write-Step "Failed SQL connectivity ($($failed.Count) servers)" 'Yellow'
    $failed | Select-Object InputName, Error | Format-List
}

# ── Optional framework smoke test ────────────────────────────────────────────
if ($RunFrameworkSmoke) {
    Write-Step 'Running framework smoke test'

    $settingsTemplate = Join-Path -Path $FrameworkRoot -ChildPath 'settings.fast.json'
    $scriptPath       = Join-Path -Path $FrameworkRoot -ChildPath 'Scripts\Invoke-Validation.ps1'

    if (-not (Test-Path $settingsTemplate -PathType Leaf)) { throw "settings.fast.json not found: $settingsTemplate" }
    if (-not (Test-Path $scriptPath       -PathType Leaf)) { throw "Invoke-Validation.ps1 not found: $scriptPath" }

    # v2.0: create a TEMP config file — never mutate the original settings.fast.json
    $smokeConfig = Get-Content -Path $settingsTemplate -Raw | ConvertFrom-Json
    $smokeConfig.ServerListFile           = $ValidatedServerListFile
    $smokeConfig.TrustServerCertificate   = $true
    $smokeConfig.RetryCount               = 0
    $smokeConfig.CommandTimeoutSeconds    = 30
    $smokeConfig.SqlConnectionTimeoutSeconds = 5
    $smokeConfig.ValidationTimeoutSeconds = 45

    $tempConfig = [System.IO.Path]::GetTempFileName() -replace '\.tmp$', '.smoke.json'
    $smokeConfig | ConvertTo-Json -Depth 10 | Set-Content -Path $tempConfig -Encoding utf8
    Write-Host "Smoke config written to temp file: $tempConfig"

    try {
        PowerShell.exe -NoProfile -ExecutionPolicy Bypass `
            -File $scriptPath -Stage PRE -PatchBatchId $PatchBatchId -ConfigPath $tempConfig
    }
    finally {
        Remove-Item -Path $tempConfig -Force -ErrorAction SilentlyContinue
        Write-Host 'Smoke config temp file removed.'
    }
}

Write-Step 'Preflight complete' 'Green'
Write-Host ("PASS: {0}   FAIL: {1}" -f $passed.Count, $failed.Count)
