$script:ValidationLogFile = $null
$script:LogMutexName      = 'Global\SQLPatchValidation_Log_{0}' -f $env:COMPUTERNAME

function Initialize-ValidationLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogRoot,
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][string]$PatchBatchId
    )

    $date   = Get-Date -Format 'yyyyMMdd'
    $folder = Join-Path -Path $LogRoot -ChildPath $date

    if (-not (Test-Path -Path $folder -PathType Container)) {
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
    }

    $script:ValidationLogFile = Join-Path -Path $folder -ChildPath (
        'PatchValidation_{0}_{1}_{2}.log' -f $Stage, $PatchBatchId, (Get-Date -Format 'HHmmss')
    )
    return $script:ValidationLogFile
}

function Write-ValidationLog {
    <#
    .SYNOPSIS
        Thread-safe timestamped log writer.
        Pass -LogFilePath from parallel/child contexts where $script: is not shared.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('INFO','WARN','ERROR','DEBUG')]
        [string]$Level = 'INFO',

        [Parameter(Mandatory)][string]$Message,

        [string]$ServerName,
        [string]$ValidationType,
        [string]$LogFilePath,
        [System.Exception]$Exception
    )

    $parts = @(
        (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'),
        $Level.PadRight(5),
        (if ($ServerName)     { $ServerName     } else { '-' }),
        (if ($ValidationType) { $ValidationType } else { '-' }),
        $Message
    )
    if ($Exception) { $parts += 'Exception={0}' -f $Exception.Message }

    $line       = $parts -join ' | '
    $targetFile = if ($LogFilePath) { $LogFilePath } else { $script:ValidationLogFile }

    Write-Host $line

    if ($targetFile) {
        $mutex = $null
        try {
            $mutex = [System.Threading.Mutex]::new($false, $script:LogMutexName)
            [void]$mutex.WaitOne(5000)
            $line | Out-File -FilePath $targetFile -Append -Encoding utf8
        }
        finally {
            if ($mutex) {
                try   { $mutex.ReleaseMutex() } catch { }
                $mutex.Dispose()
            }
        }
    }
}

Export-ModuleMember -Function Initialize-ValidationLog, Write-ValidationLog
