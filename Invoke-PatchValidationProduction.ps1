<#
.SYNOPSIS
    v2.0 Production wrapper — FAST or FULL validation for one patch window.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('PRE','POST')][string]$Stage,
    [Parameter(Mandatory)][string]$PatchBatchId,
    [ValidateSet('FAST','FULL')][string]$Mode = 'FAST',
    [string]$FrameworkRoot             = 'C:\temp\Phase1_RunID_Framework',
    [string]$RawServerListFile         = 'C:\temp\PatchingServers.txt',
    [string]$ValidatedServerListFile   = 'C:\temp\PatchingServers.Validated.txt',
    [switch]$SkipPreflight
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Message, [string]$Color = 'Cyan')
    Write-Host ''
    Write-Host "== $Message ==" -ForegroundColor $Color
}

$preflightScript  = Join-Path -Path $FrameworkRoot -ChildPath 'Scripts\Invoke-ProductionPreflight.ps1'
$validationScript = Join-Path -Path $FrameworkRoot -ChildPath 'Scripts\Invoke-Validation.ps1'
$configFile       = if ($Mode -eq 'FAST') { 'settings.production.fast.json' } else { 'settings.production.full.json' }
$configPath       = Join-Path -Path $FrameworkRoot -ChildPath $configFile

foreach ($path in @($validationScript, $configPath)) {
    if (-not (Test-Path -Path $path -PathType Leaf)) {
        throw "Required file not found: $path"
    }
}

# ── Preflight ─────────────────────────────────────────────────────────────────
if (-not $SkipPreflight) {
    if (-not (Test-Path -Path $preflightScript -PathType Leaf)) {
        throw "Preflight script not found: $preflightScript"
    }
    Write-Step "Running SQL connectivity preflight  [Mode=$Mode]"
    PowerShell.exe -NoProfile -ExecutionPolicy Bypass -File $preflightScript `
        -FrameworkRoot           $FrameworkRoot `
        -ServerListFile          $RawServerListFile `
        -ValidatedServerListFile $ValidatedServerListFile `
        -PatchBatchId            "$PatchBatchId-PREFLIGHT"

    if ($LASTEXITCODE -ne 0) {
        throw "Preflight exited with code $LASTEXITCODE — aborting."
    }
}

# ── Validate server list ──────────────────────────────────────────────────────
if (-not (Test-Path -Path $ValidatedServerListFile -PathType Leaf)) {
    throw "Validated server list not found: $ValidatedServerListFile"
}

$validatedServers = @(
    Get-Content -Path $ValidatedServerListFile |
        ForEach-Object { $_.Trim() } |
        Where-Object   { $_ }
)

if ($validatedServers.Count -eq 0) {
    throw "Validated server list is empty: $ValidatedServerListFile"
}

# ── Run validation ────────────────────────────────────────────────────────────
Write-Step "$Stage validation started  [Mode=$Mode  PatchBatchId=$PatchBatchId  Servers=$($validatedServers.Count)]"

PowerShell.exe -NoProfile -ExecutionPolicy Bypass -File $validationScript `
    -Stage       $Stage `
    -PatchBatchId $PatchBatchId `
    -ConfigPath  $configPath

if ($LASTEXITCODE -ne 0) {
    throw "Validation script exited with code $LASTEXITCODE"
}

Write-Step 'Validation command completed successfully' 'Green'
