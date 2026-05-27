# =============================================================================
# Common.psm1  v2.0
# =============================================================================

function Get-ValidationConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -Path $Path -PathType Leaf)) { throw "Config not found: $Path" }
    return Get-Content -Path $Path -Raw | ConvertFrom-Json
}

function Get-ValidationServers {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ServerListFile)
    if (-not (Test-Path -Path $ServerListFile -PathType Leaf)) { throw "Server list not found: $ServerListFile" }
    Get-Content -Path $ServerListFile |
        ForEach-Object { $_.Trim() } |
        Where-Object   { $_ -and -not $_.StartsWith('#') } |
        Select-Object  -Unique
}

# ── Repository helpers ────────────────────────────────────────────────────────

function New-RepositoryConnection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServerInstance,
        [Parameter(Mandatory)][string]$DatabaseName
    )
    $cs = 'Data Source={0};Initial Catalog={1};Integrated Security=SSPI;Application Name=SQLPatchValidation' `
          -f $ServerInstance, $DatabaseName
    return New-Object System.Data.SqlClient.SqlConnection($cs)
}

function Invoke-RepositoryCommand {
    # Unified internal helper – not exported
    param(
        [ValidateSet('Scalar','NonQuery')][string]$Mode = 'NonQuery',
        [Parameter(Mandatory)][string]$ServerInstance,
        [Parameter(Mandatory)][string]$DatabaseName,
        [Parameter(Mandatory)][string]$CommandText,
        [hashtable]$Parameters = @{},
        [int]$CommandTimeoutSeconds = 120
    )
    $connection = New-RepositoryConnection -ServerInstance $ServerInstance -DatabaseName $DatabaseName
    $command    = New-Object System.Data.SqlClient.SqlCommand($CommandText, $connection)
    $command.CommandTimeout = $CommandTimeoutSeconds
    foreach ($key in $Parameters.Keys) {
        [void]$command.Parameters.AddWithValue($key, $Parameters[$key])
    }
    try {
        $connection.Open()
        if ($Mode -eq 'Scalar') { return $command.ExecuteScalar() }
        else                    { [void]$command.ExecuteNonQuery() }
    }
    finally { $connection.Dispose() }
}

function Invoke-RepositoryScalar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServerInstance,
        [Parameter(Mandatory)][string]$DatabaseName,
        [Parameter(Mandatory)][string]$CommandText,
        [hashtable]$Parameters = @{},
        [int]$CommandTimeoutSeconds = 120
    )
    return Invoke-RepositoryCommand -Mode Scalar `
        -ServerInstance $ServerInstance -DatabaseName $DatabaseName `
        -CommandText $CommandText -Parameters $Parameters `
        -CommandTimeoutSeconds $CommandTimeoutSeconds
}

function Invoke-RepositoryNonQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServerInstance,
        [Parameter(Mandatory)][string]$DatabaseName,
        [Parameter(Mandatory)][string]$CommandText,
        [hashtable]$Parameters = @{},
        [int]$CommandTimeoutSeconds = 120
    )
    Invoke-RepositoryCommand -Mode NonQuery `
        -ServerInstance $ServerInstance -DatabaseName $DatabaseName `
        -CommandText $CommandText -Parameters $Parameters `
        -CommandTimeoutSeconds $CommandTimeoutSeconds
}

# ── Run lifecycle ─────────────────────────────────────────────────────────────

function New-ValidationRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][ValidateSet('PRE','POST')]$Stage,
        [Parameter(Mandatory)][string]$PatchBatchId,
        [Parameter(Mandatory)][int]$TotalServers
    )
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $hostName = $env:COMPUTERNAME
    return [int](Invoke-RepositoryScalar `
        -ServerInstance        $Config.RepositoryServer `
        -DatabaseName          $Config.RepositoryDatabase `
        -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
        -CommandText @'
EXEC dbo.usp_ValidationRun_Start
    @PatchBatchId  = @PatchBatchId,
    @Stage         = @Stage,
    @ExecutedBy    = @ExecutedBy,
    @ExecutionHost = @ExecutionHost,
    @TotalServers  = @TotalServers;
'@ `
        -Parameters @{
            '@PatchBatchId'  = $PatchBatchId
            '@Stage'         = $Stage
            '@ExecutedBy'    = $identity
            '@ExecutionHost' = $hostName
            '@TotalServers'  = $TotalServers
        })
}

function Complete-ValidationRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][int]$RunId,
        [Parameter(Mandatory)][ValidateSet('SUCCESS','FAILED','COMPLETED_WITH_WARNINGS')]$Status,
        [string]$Message
    )
    Invoke-RepositoryNonQuery `
        -ServerInstance        $Config.RepositoryServer `
        -DatabaseName          $Config.RepositoryDatabase `
        -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
        -CommandText 'EXEC dbo.usp_ValidationRun_Complete @RunId=@RunId, @Status=@Status, @Message=@Message;' `
        -Parameters @{
            '@RunId'   = $RunId
            '@Status'  = $Status
            '@Message' = if ($Message) { $Message } else { [DBNull]::Value }
        }
}

# ── Result writer ─────────────────────────────────────────────────────────────

function Write-ValidationResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][int]$RunId,
        [Parameter(Mandatory)][string]$ServerName,
        [Parameter(Mandatory)][string]$ValidationType,
        [Parameter(Mandatory)][string]$ResultName,
        [Parameter(Mandatory)][string]$ResultKey,
        [string]$ExpectedValue,
        [string]$ActualValue,
        [Parameter(Mandatory)]
        [ValidateSet('PASS','FAIL','WARN','INFO','ERROR')]$ValidationStatus,
        [object]$Details
    )

    $detailsJson = $null
    if ($null -ne $Details) { $detailsJson = $Details | ConvertTo-Json -Depth 8 -Compress }

    Invoke-RepositoryNonQuery `
        -ServerInstance        $Config.RepositoryServer `
        -DatabaseName          $Config.RepositoryDatabase `
        -CommandTimeoutSeconds $Config.CommandTimeoutSeconds `
        -CommandText @'
EXEC dbo.usp_ValidationResult_Insert
    @RunId           = @RunId,
    @ServerName      = @ServerName,
    @ValidationType  = @ValidationType,
    @ResultName      = @ResultName,
    @ResultKey       = @ResultKey,
    @ExpectedValue   = @ExpectedValue,
    @ActualValue     = @ActualValue,
    @ValidationStatus= @ValidationStatus,
    @DetailsJson     = @DetailsJson;
'@ `
        -Parameters @{
            '@RunId'            = $RunId
            '@ServerName'       = $ServerName
            '@ValidationType'   = $ValidationType
            '@ResultName'       = $ResultName
            '@ResultKey'        = $ResultKey
            '@ExpectedValue'    = if ($ExpectedValue) { $ExpectedValue } else { [DBNull]::Value }
            '@ActualValue'      = if ($ActualValue)   { $ActualValue   } else { [DBNull]::Value }
            '@ValidationStatus' = $ValidationStatus
            '@DetailsJson'      = if ($detailsJson)   { $detailsJson   } else { [DBNull]::Value }
        }
}

# ── Target query ──────────────────────────────────────────────────────────────

function Invoke-TargetQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ServerInstance,
        [Parameter(Mandatory)][string]$Query,
        [string]$DatabaseName = 'master',
        [int]$CommandTimeoutSeconds = 120,
        [int]$ConnectionTimeoutSeconds = 5,
        [bool]$TrustServerCertificate = $false
    )
    $p = @{
        ServerInstance    = $ServerInstance
        Database          = $DatabaseName
        Query             = $Query
        QueryTimeout      = $CommandTimeoutSeconds
        ConnectionTimeout = $ConnectionTimeoutSeconds
        ErrorAction       = 'Stop'
    }
    if ($TrustServerCertificate) { $p.TrustServerCertificate = $true }
    Invoke-Sqlcmd @p
}

# ── Retry helper ──────────────────────────────────────────────────────────────

function Invoke-WithRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [int]$RetryCount = 2,
        [int]$RetryDelaySeconds = 10,
        [string]$OperationName = 'Operation'
    )
    $attempt = 0
    while ($true) {
        try { return & $ScriptBlock }
        catch {
            $attempt++
            if ($attempt -gt $RetryCount) { throw }
            Write-ValidationLog -Level WARN `
                -Message ('{0} failed. Retry {1}/{2} in {3}s.' -f $OperationName, $attempt, $RetryCount, $RetryDelaySeconds) `
                -Exception $_.Exception
            Start-Sleep -Seconds $RetryDelaySeconds
        }
    }
}

Export-ModuleMember -Function `
    Get-ValidationConfig, Get-ValidationServers,
    New-RepositoryConnection, Invoke-RepositoryScalar, Invoke-RepositoryNonQuery,
    Write-ValidationResult,
    New-ValidationRun, Complete-ValidationRun,
    Invoke-TargetQuery,
    Invoke-WithRetry
