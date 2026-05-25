<#
<<<<<<< Updated upstream
.SYNOPSIS  Azure VM Inventory — collects data AND builds a self-contained HTML dashboard.

.DESCRIPTION
  One script, one output folder, no upload step:
    AzureVMInventory_<timestamp>\
      Dashboard.html   <-- OPEN THIS. Data is already embedded.
      VMs.csv          <-- raw data, optional
      Disks.csv
      SQL.csv
      Errors.log

  In Azure Cloud Shell, click "Manage files" -> "Download" and pick Dashboard.html.
  Double-click locally. Done.

.PARAMETERS
  -VMListFile        text file of VM names (one per line)
  -SubscriptionFile  text file of subscription IDs/names
  -VMName            inline VM names
  -SubscriptionId    inline subscription IDs/names
  -SkipRunCommand    skip in-guest scan (faster, Azure-only data)
=======
.SYNOPSIS  Azure VM Inventory — focused, lightweight, Cloud Shell ready.

.DESCRIPTION
  Collects ONLY the essentials:
    VM    : name, hostname, IP, size, vCPU, RAM, OS edition/version,
            disk count + type, total storage, last boot, power state
    Drives: drive letter / mount, total GB, used GB, free GB, free %
    SQL   : edition, version, named instances, services with status
            and start mode, max memory, service last-restart time

  Outputs:
    - VMs.csv
    - Drives.csv
    - SQL.csv
    - Dashboard.html (light theme, all data embedded)

.USAGE (Azure Cloud Shell — PowerShell)
    Manage files -> upload this script (and optional vms.txt)
    Run:
      ./Get-AzureVMInventory.ps1
      ./Get-AzureVMInventory.ps1 -VMListFile ./vms.txt
      ./Get-AzureVMInventory.ps1 -SubscriptionFile ./subs.txt
    Then Manage files -> download Dashboard.html
>>>>>>> Stashed changes
#>

[CmdletBinding()]
param(
    [string]$VMListFile,
    [string]$SubscriptionFile,
    [string[]]$VMName,
    [string[]]$SubscriptionId,
    [string]$OutputPath = (Join-Path $PWD "AzureVMInventory_$(Get-Date -Format 'yyyyMMdd_HHmmss')"),
    [switch]$SkipRunCommand
)

$ErrorActionPreference = 'Continue'
if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
$errorLog = Join-Path $OutputPath 'Errors.log'
function Log-Err($msg) { Add-Content -Path $errorLog -Value "[$(Get-Date -Format 'HH:mm:ss')] $msg"; Write-Warning $msg }
function Log-Info($msg) { Add-Content -Path $errorLog -Value "[$(Get-Date -Format 'HH:mm:ss')] INFO: $msg" }

Write-Host "==> Output directory: $OutputPath" -ForegroundColor Cyan

function Get-Prop { param($Object,[string]$Path,$Default='')
    if ($null -eq $Object) { return $Default }
    $cur = $Object
    foreach ($p in ($Path -split '\.')) {
        if ($null -eq $cur) { return $Default }
        try { $cur = $cur.$p } catch { return $Default }
    }
    if ($null -eq $cur) { return $Default } else { return $cur }
}

function Read-ListFile { param([string]$Path)
    if (-not (Test-Path $Path)) { throw "File not found: $Path" }
    Get-Content -Path $Path |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') } |
        ForEach-Object { ($_ -split '[#;]')[0].Trim() } |
        Where-Object { $_ }
}

# ---------- Inputs ----------
<<<<<<< Updated upstream
$targetVMs  = @(); $targetSubs = @()
=======
$targetVMs = @(); $targetSubs = @()
>>>>>>> Stashed changes
if ($VMListFile)       { $targetVMs  += Read-ListFile -Path $VMListFile }
if ($VMName)           { $targetVMs  += $VMName }
if ($SubscriptionFile) { $targetSubs += Read-ListFile -Path $SubscriptionFile }
if ($SubscriptionId)   { $targetSubs += $SubscriptionId }
$targetVMs  = @($targetVMs  | Select-Object -Unique)
$targetSubs = @($targetSubs | Select-Object -Unique)
<<<<<<< Updated upstream

if ($targetVMs.Count)  { Write-Host "==> Filtering to $($targetVMs.Count) VM name(s)" -ForegroundColor Cyan }
if ($targetSubs.Count) { Write-Host "==> Filtering to $($targetSubs.Count) subscription(s)" -ForegroundColor Cyan }
if (-not $targetVMs.Count -and -not $targetSubs.Count) {
    Write-Host "==> No filters; scanning all accessible subscriptions" -ForegroundColor Yellow
}

# ---------- Auth ----------
if (-not (Get-AzContext -ErrorAction SilentlyContinue)) {
    try { Connect-AzAccount -ErrorAction Stop | Out-Null } catch { throw "Login failed: $($_.Exception.Message)" }
}

# ---------- Subscriptions ----------
try { $allSubs = Get-AzSubscription -ErrorAction Stop } catch { throw "Cannot list subscriptions: $($_.Exception.Message)" }
if ($targetSubs.Count) {
    $subs = @()
    foreach ($s in $targetSubs) {
        $m = $allSubs | Where-Object { $_.Id -eq $s -or $_.Name -eq $s }
        if ($m) { $subs += $m } else { Log-Err "Subscription not found: $s" }
    }
} else { $subs = $allSubs | Where-Object { $_.State -eq 'Enabled' } }
$subs = @($subs | Sort-Object Id -Unique)
Write-Host "==> Scanning $($subs.Count) subscription(s)`n" -ForegroundColor Cyan
if ($subs.Count -eq 0) { throw "No subscriptions to scan." }

# ---------- Collections ----------
$vmInventory   = New-Object System.Collections.Generic.List[object]
$diskInventory = New-Object System.Collections.Generic.List[object]
$sqlInventory  = New-Object System.Collections.Generic.List[object]
$notFound      = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($n in $targetVMs) { [void]$notFound.Add($n) }

# Cached SKU catalog
$skuCache = @{}
function Get-SizeInfo { param([string]$Location,[string]$SkuName)
    if (-not $skuCache.ContainsKey($Location)) {
        $skuCache[$Location] = @{}
        try {
            $skus = Get-AzComputeResourceSku -Location $Location -ErrorAction Stop |
                    Where-Object { $_.ResourceType -eq 'virtualMachines' }
            foreach ($sku in $skus) {
                $c = ($sku.Capabilities | Where-Object Name -eq 'vCPUs').Value
                $m = ($sku.Capabilities | Where-Object Name -eq 'MemoryGB').Value
                $d = ($sku.Capabilities | Where-Object Name -eq 'MaxDataDiskCount').Value
                $skuCache[$Location][$sku.Name] = [PSCustomObject]@{
                    Cores = if ($c){[int]$c}else{$null}
                    MemGB = if ($m){[double]$m}else{$null}
                    MaxDD = if ($d){[int]$d}else{$null}
                }
            }
        } catch { Log-Err "SKU catalog $Location : $($_.Exception.Message)" }
    }
    if ($skuCache[$Location].ContainsKey($SkuName)) { return $skuCache[$Location][$SkuName] }
    return [PSCustomObject]@{ Cores=$null; MemGB=$null; MaxDD=$null }
}

# ---------- In-guest scripts ----------
$winScript = @'
$ErrorActionPreference = 'SilentlyContinue'
$out = [ordered]@{}
$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$out.Hostname = $env:COMPUTERNAME
$out.FQDN = "$($cs.DNSHostName).$($cs.Domain)"
$out.DomainJoined = $cs.PartOfDomain
$out.Domain = $cs.Domain
$out.OSName = $os.Caption
$out.OSBuild = $os.BuildNumber
$out.LastBootTime = $os.LastBootUpTime
$drives = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
    "{0}|{1}|{2:N1}GB|{3:N1}GB|{4:N1}%" -f $_.DeviceID,$_.FileSystem,($_.Size/1GB),($_.FreeSpace/1GB),(($_.Size-$_.FreeSpace)/$_.Size*100)
}
$out.Drives = ($drives -join '; ')
$pending = $false
if (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending' -EA SilentlyContinue) {$pending=$true}
if (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired' -EA SilentlyContinue) {$pending=$true}
$out.PendingReboot = $pending
$sqlData = @()
$sqlInstances = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -EA SilentlyContinue
if ($sqlInstances) {
    foreach ($prop in $sqlInstances.PSObject.Properties) {
        if ($prop.Name -in 'PSPath','PSParentPath','PSChildName','PSDrive','PSProvider') { continue }
        $instName = $prop.Name; $instId = $prop.Value
        $setup = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$instId\Setup" -EA SilentlyContinue
        $svcName = if ($instName -eq 'MSSQLSERVER') {'MSSQLSERVER'} else {"MSSQL`$$instName"}
        $svc = Get-Service -Name $svcName -EA SilentlyContinue
        $dbs = ''
        try {
            $serverName = if ($instName -eq 'MSSQLSERVER') {$env:COMPUTERNAME} else {"$env:COMPUTERNAME\$instName"}
            $conn = New-Object System.Data.SqlClient.SqlConnection "Server=$serverName;Integrated Security=True;Connection Timeout=10"
            $conn.Open()
            $cmd = $conn.CreateCommand(); $cmd.CommandText = "SELECT name,recovery_model_desc FROM sys.databases"
            $rdr = $cmd.ExecuteReader(); $list = @()
            while ($rdr.Read()) { $list += "$($rdr['name'])($($rdr['recovery_model_desc']))" }
            $dbs = $list -join ','; $conn.Close()
        } catch { $dbs = "ERR:$($_.Exception.Message)" }
        $sqlData += [PSCustomObject]@{
            Instance=$instName; Edition=$setup.Edition; Version=$setup.Version
            PatchLevel=$setup.PatchLevel; ServiceState=$svc.Status; StartMode=$svc.StartType; Databases=$dbs
        }
    }
}
$out.SQL = ($sqlData | ConvertTo-Json -Compress -Depth 3)
$out | ConvertTo-Json -Compress -Depth 4
'@

=======

if ($targetVMs.Count)  { Write-Host "==> Filtering to $($targetVMs.Count) VM(s)" -ForegroundColor Cyan }
if ($targetSubs.Count) { Write-Host "==> Filtering to $($targetSubs.Count) sub(s)" -ForegroundColor Cyan }

# ---------- Auth ----------
if (-not (Get-AzContext -ErrorAction SilentlyContinue)) {
    try { Connect-AzAccount -ErrorAction Stop | Out-Null } catch { throw "Login failed: $($_.Exception.Message)" }
}

try { $allSubs = Get-AzSubscription -ErrorAction Stop } catch { throw "Cannot list subscriptions: $($_.Exception.Message)" }
if ($targetSubs.Count) {
    $subs = @()
    foreach ($s in $targetSubs) {
        $m = $allSubs | Where-Object { $_.Id -eq $s -or $_.Name -eq $s }
        if ($m) { $subs += $m } else { Log-Err "Subscription not found: $s" }
    }
} else { $subs = $allSubs | Where-Object { $_.State -eq 'Enabled' } }
$subs = @($subs | Sort-Object Id -Unique)
Write-Host "==> Scanning $($subs.Count) subscription(s)`n" -ForegroundColor Cyan
if ($subs.Count -eq 0) { throw "No subscriptions to scan." }

# ---------- Collections ----------
$vmInventory     = New-Object System.Collections.Generic.List[object]
$driveInventory  = New-Object System.Collections.Generic.List[object]
$sqlInventory    = New-Object System.Collections.Generic.List[object]
$notFound        = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($n in $targetVMs) { [void]$notFound.Add($n) }

# Cached SKU catalog -> CPU/RAM
$skuCache = @{}
function Get-SizeInfo { param([string]$Location,[string]$SkuName)
    if (-not $skuCache.ContainsKey($Location)) {
        $skuCache[$Location] = @{}
        try {
            $skus = Get-AzComputeResourceSku -Location $Location -ErrorAction Stop |
                    Where-Object { $_.ResourceType -eq 'virtualMachines' }
            foreach ($sku in $skus) {
                $c = ($sku.Capabilities | Where-Object Name -eq 'vCPUs').Value
                $m = ($sku.Capabilities | Where-Object Name -eq 'MemoryGB').Value
                $skuCache[$Location][$sku.Name] = [PSCustomObject]@{
                    Cores = if ($c){[int]$c}else{$null}
                    MemGB = if ($m){[double]$m}else{$null}
                }
            }
        } catch { Log-Err "SKU $Location : $($_.Exception.Message)" }
    }
    if ($skuCache[$Location].ContainsKey($SkuName)) { return $skuCache[$Location][$SkuName] }
    return [PSCustomObject]@{ Cores=$null; MemGB=$null }
}

# ====================================================================
# WINDOWS IN-GUEST SCRIPT — drives + SQL (focused, InfoSec-safe)
# ====================================================================
$winScript = @'
$ErrorActionPreference = 'SilentlyContinue'
$out = [ordered]@{}

# OS / hostname
$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$out.Hostname     = $env:COMPUTERNAME
$out.FQDN         = "$($cs.DNSHostName).$($cs.Domain)"
$out.Domain       = $cs.Domain
$out.OSEdition    = $os.Caption
$out.OSVersion    = $os.Version
try { $out.LastBootTime = ($os.LastBootUpTime).ToString('yyyy-MM-dd HH:mm:ss') } catch { $out.LastBootTime = "$($os.LastBootUpTime)" }

# Drives (free / used / %)
$drives = @()
foreach ($d in (Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3")) {
    $totalGB = if ($d.Size) { [math]::Round($d.Size/1GB, 1) } else { 0 }
    $freeGB  = if ($d.FreeSpace) { [math]::Round($d.FreeSpace/1GB, 1) } else { 0 }
    $usedGB  = [math]::Round($totalGB - $freeGB, 1)
    $freePct = if ($d.Size -gt 0) { [math]::Round(($d.FreeSpace/$d.Size)*100, 1) } else { 0 }
    $drives += [PSCustomObject]@{
        Drive=$d.DeviceID; FileSystem=$d.FileSystem
        TotalGB=$totalGB; UsedGB=$usedGB; FreeGB=$freeGB; FreePercent=$freePct
    }
}
$out.Drives = $drives

# SQL: services with status + start mode + last-start time
$sqlServices = @()
$sqlInstanceNames = New-Object System.Collections.Generic.HashSet[string]
$services = Get-Service | Where-Object {
    $_.Name -eq 'MSSQLSERVER' -or
    $_.Name -like 'MSSQL$*' -or
    $_.Name -eq 'SQLSERVERAGENT' -or
    $_.Name -like 'SQLAgent$*' -or
    $_.Name -eq 'SQLBrowser' -or
    $_.Name -eq 'SQLWriter' -or
    $_.Name -like 'MSSQLFDLauncher*' -or
    $_.Name -like 'ReportServer*' -or
    $_.Name -like 'MSOLAP*'
}
foreach ($svc in $services) {
    $startTime = ''
    try {
        $cimSvc = Get-CimInstance Win32_Service -Filter "Name='$($svc.Name -replace "'","''")'"
        if ($cimSvc -and $cimSvc.ProcessId -gt 0) {
            $proc = Get-Process -Id $cimSvc.ProcessId -EA SilentlyContinue
            if ($proc) { $startTime = $proc.StartTime.ToString('yyyy-MM-dd HH:mm:ss') }
        }
    } catch {}
    $sqlServices += [PSCustomObject]@{
        ServiceName=$svc.Name; DisplayName=$svc.DisplayName
        Status="$($svc.Status)"; StartMode="$($svc.StartType)"
        ServiceStartTime=$startTime
    }
    if ($svc.Name -eq 'MSSQLSERVER') { [void]$sqlInstanceNames.Add('MSSQLSERVER') }
    elseif ($svc.Name -match '^MSSQL\$(.+)$') { [void]$sqlInstanceNames.Add($Matches[1]) }
}
$out.SQLServices = $sqlServices

# WMI SQL provider for edition/version (Microsoft's official inventory API)
$wmiNamespaces = @(
    'root\Microsoft\SqlServer\ComputerManagement17',
    'root\Microsoft\SqlServer\ComputerManagement16',
    'root\Microsoft\SqlServer\ComputerManagement15',
    'root\Microsoft\SqlServer\ComputerManagement14',
    'root\Microsoft\SqlServer\ComputerManagement13',
    'root\Microsoft\SqlServer\ComputerManagement12',
    'root\Microsoft\SqlServer\ComputerManagement11'
)
$wmiSql = @{}
foreach ($ns in $wmiNamespaces) {
    $svcs = Get-CimInstance -Namespace $ns -ClassName SqlService -EA SilentlyContinue
    if ($svcs) {
        foreach ($s in $svcs) {
            if ($s.SQLServiceType -eq 1) {
                $iname = if ($s.ServiceName -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { $s.ServiceName -replace '^MSSQL\$','' }
                if (-not $wmiSql.ContainsKey($iname)) {
                    $wmiSql[$iname] = @{ Version=$s.Version; Edition=$s.SKUNAME }
                    [void]$sqlInstanceNames.Add($iname)
                }
            }
        }
        if ($wmiSql.Count -gt 0) { break }
    }
}

# For each instance: connect to SQL and get edition, version, max memory, databases
$sqlDetails = @()
foreach ($inst in $sqlInstanceNames) {
    $detail = [ordered]@{
        Instance=$inst; Edition=''; Version=''; ProductLevel=''
        MaxMemoryMB=''; Databases=''; ConnectionStatus=''
    }
    if ($wmiSql.ContainsKey($inst)) {
        $detail.Edition = $wmiSql[$inst].Edition
        $detail.Version = $wmiSql[$inst].Version
    }
    try {
        $serverName = if ($inst -eq 'MSSQLSERVER') { $env:COMPUTERNAME } else { "$env:COMPUTERNAME\$inst" }
        $conn = New-Object System.Data.SqlClient.SqlConnection "Server=$serverName;Integrated Security=True;Connection Timeout=8;Application Name=AzInventory"
        $conn.Open()
        # Edition / Version / Level
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = "SELECT CAST(SERVERPROPERTY('Edition') AS NVARCHAR(200)) AS Edition, CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(50)) AS Version, CAST(SERVERPROPERTY('ProductLevel') AS NVARCHAR(50)) AS PLevel"
        $rdr = $cmd.ExecuteReader()
        if ($rdr.Read()) {
            $detail.Edition = "$($rdr['Edition'])"
            $detail.Version = "$($rdr['Version'])"
            $detail.ProductLevel = "$($rdr['PLevel'])"
        }
        $rdr.Close()
        # Max memory
        $cmd.CommandText = "SELECT CAST(value_in_use AS NVARCHAR(20)) AS v FROM sys.configurations WHERE name = 'max server memory (MB)'"
        $rdr = $cmd.ExecuteReader()
        if ($rdr.Read()) { $detail.MaxMemoryMB = "$($rdr['v'])" }
        $rdr.Close()
        # Databases
        $cmd.CommandText = "SELECT name, recovery_model_desc FROM sys.databases"
        $rdr = $cmd.ExecuteReader()
        $dbs = @()
        while ($rdr.Read()) { $dbs += "$($rdr['name'])($($rdr['recovery_model_desc']))" }
        $detail.Databases = ($dbs -join ',')
        $rdr.Close()
        $conn.Close()
        $detail.ConnectionStatus = 'OK'
    } catch {
        $detail.ConnectionStatus = "Err:$($_.Exception.Message -replace ',',';')"
    }
    $sqlDetails += [PSCustomObject]$detail
}
$out.SQLInstances = @($sqlInstanceNames)
$out.SQLDetails = $sqlDetails

$out | ConvertTo-Json -Compress -Depth 6
'@

# ====================================================================
# LINUX IN-GUEST SCRIPT
# ====================================================================
>>>>>>> Stashed changes
$linScript = @'
echo "---HOSTNAME---"; hostname -f 2>/dev/null || hostname
echo "---OS---"; cat /etc/os-release 2>/dev/null | grep "PRETTY_NAME="
echo "---UPTIME---"; uptime -s 2>/dev/null
<<<<<<< Updated upstream
echo "---DRIVES---"; df -hPT --output=source,fstype,size,used,avail,pcent,target | grep -vE "tmpfs|udev|overlay|squashfs"
echo "---SQL---"
if systemctl is-active mssql-server >/dev/null 2>&1; then
  systemctl status mssql-server --no-pager | grep -E "Active|Loaded"
else echo "no_mssql"; fi
echo "---PENDINGREBOOT---"
if [ -f /var/run/reboot-required ]; then echo "YES"; else echo "NO"; fi
=======
echo "---KERNEL---"; uname -r
echo "---DRIVES---"
df -BG --output=source,fstype,size,used,avail,pcent,target 2>/dev/null | tail -n +2 | grep -vE "tmpfs|udev|overlay|squashfs|devtmpfs"
echo "---SQL---"
if systemctl is-active mssql-server >/dev/null 2>&1; then
    echo "STATUS:active"
    systemctl show mssql-server --property=ActiveEnterTimestamp 2>/dev/null
    if [ -f /opt/mssql/bin/sqlservr ]; then
        /opt/mssql/bin/sqlservr --version 2>/dev/null | head -3
    fi
else
    echo "STATUS:inactive"
fi
>>>>>>> Stashed changes
'@

function Test-SqlFromImage {
    param($vm)
    $pub = (Get-Prop $vm 'StorageProfile.ImageReference.Publisher').ToString().ToLower()
    $off = (Get-Prop $vm 'StorageProfile.ImageReference.Offer').ToString().ToLower()
    $sku = (Get-Prop $vm 'StorageProfile.ImageReference.Sku').ToString().ToLower()
    if ($pub -like 'microsoftsqlserver*' -or $pub -eq 'microsoft-sqlserver-byol') { return $true }
    if ($off -match 'sql' -or $sku -match 'sql' -or $off -match 'mssql' -or $sku -match 'mssql') { return $true }
    return $false
}

# ---------- Main loop ----------
foreach ($sub in $subs) {
    Write-Host "=== Subscription: $($sub.Name) ===" -ForegroundColor Green
    try { Set-AzContext -SubscriptionId $sub.Id -ErrorAction Stop | Out-Null }
<<<<<<< Updated upstream
    catch { Log-Err "Cannot switch to $($sub.Name): $($_.Exception.Message)"; continue }

    $sqlVmResources = @{}
    try {
        $sqlRes = Get-AzResource -ResourceType 'Microsoft.SqlVirtualMachine/sqlVirtualMachines' -ErrorAction SilentlyContinue
        foreach ($r in $sqlRes) { $sqlVmResources[$r.Name.ToLower()] = $r }
        if ($sqlRes) { Log-Info "Found $($sqlRes.Count) registered SQL VMs in $($sub.Name)" }
    } catch { Log-Err "SqlVirtualMachine enum failed: $($_.Exception.Message)" }

    $allVMs = @()
    try { $allVMs = Get-AzVM -Status -ErrorAction Stop }
    catch { Log-Err "Get-AzVM failed in $($sub.Name): $($_.Exception.Message)"; continue }

    if ($targetVMs.Count) { $vms = $allVMs | Where-Object { $targetVMs -contains $_.Name } }
    else { $vms = $allVMs }
    Write-Host "    $($vms.Count) matching VMs (of $($allVMs.Count) total)"
    foreach ($v in $vms) { [void]$notFound.Remove($v.Name) }
    if ($vms.Count -eq 0) { continue }

    $backupItems = @{}
    try {
        $vaults = Get-AzRecoveryServicesVault -ErrorAction SilentlyContinue
        foreach ($v in $vaults) {
            try {
                $containers = Get-AzRecoveryServicesBackupContainer -ContainerType AzureVM -VaultId $v.ID -EA SilentlyContinue
                foreach ($c in $containers) {
                    $item = Get-AzRecoveryServicesBackupItem -Container $c -WorkloadType AzureVM -VaultId $v.ID -EA SilentlyContinue
                    if ($item) { $backupItems[$c.FriendlyName.ToLower()] = $item }
                }
            } catch { Log-Err "Vault $($v.Name): $($_.Exception.Message)" }
        }
    } catch { Log-Err "Vault enum: $($_.Exception.Message)" }
=======
    catch { Log-Err "Switch failed $($sub.Name): $($_.Exception.Message)"; continue }

    $allVMs = @()
    try { $allVMs = Get-AzVM -Status -EA Stop }
    catch { Log-Err "Get-AzVM failed: $($_.Exception.Message)"; continue }
    if ($targetVMs.Count) { $vms = $allVMs | Where-Object { $targetVMs -contains $_.Name } } else { $vms = $allVMs }
    Write-Host "    $($vms.Count) matching (of $($allVMs.Count) total)"
    foreach ($v in $vms) { [void]$notFound.Remove($v.Name) }
    if ($vms.Count -eq 0) { continue }
>>>>>>> Stashed changes

    $i = 0
    foreach ($vm in $vms) {
        $i++
        Write-Host ("  [{0}/{1}] {2}" -f $i,$vms.Count,$vm.Name) -ForegroundColor White

        $sizeInfo = Get-SizeInfo -Location $vm.Location -SkuName $vm.HardwareProfile.VmSize

<<<<<<< Updated upstream
        $privIPs=@(); $pubIPs=@(); $nsgs=@(); $subnets=@(); $vnets=@()
        try {
            foreach ($nicId in @($vm.NetworkProfile.NetworkInterfaces.Id)) {
                try {
                    $nic = Get-AzNetworkInterface -ResourceId $nicId -EA Stop
                    foreach ($ipc in $nic.IpConfigurations) {
                        if ($ipc.PrivateIpAddress) { $privIPs += $ipc.PrivateIpAddress }
                        if ($ipc.PublicIpAddress) {
                            try { $pip = Get-AzPublicIpAddress -ResourceId $ipc.PublicIpAddress.Id -EA Stop
                                  if ($pip.IpAddress) { $pubIPs += $pip.IpAddress } }
                            catch { Log-Err "  PIP $($vm.Name): $($_.Exception.Message)" }
                        }
                        if ($ipc.Subnet) {
                            $p = $ipc.Subnet.Id -split '/'
                            if ($p.Length -ge 3) { $vnets += $p[-3]; $subnets += $p[-1] }
                        }
                    }
                    if ($nic.NetworkSecurityGroup) { $nsgs += ($nic.NetworkSecurityGroup.Id -split '/')[-1] }
                } catch { Log-Err "  NIC $($vm.Name): $($_.Exception.Message)" }
            }
        } catch { Log-Err "  Network $($vm.Name): $($_.Exception.Message)" }

        $osDisk = $vm.StorageProfile.OsDisk
        $osDiskSku=''; $osDiskEnc=''
        if ($osDisk -and $osDisk.Name) {
            try {
                $osd = Get-AzDisk -ResourceGroupName $vm.ResourceGroupName -DiskName $osDisk.Name -EA Stop
                $osDiskSku = Get-Prop $osd 'Sku.Name'
                $osDiskEnc = Get-Prop $osd 'Encryption.Type'
            } catch { Log-Err "  OS disk $($vm.Name): $($_.Exception.Message)" }
        }
        $dataDisksList = @()
        foreach ($dd in @($vm.StorageProfile.DataDisks)) {
            $dSku=''; $dEnc=''
            try {
                $d = Get-AzDisk -ResourceGroupName $vm.ResourceGroupName -DiskName $dd.Name -EA Stop
                $dSku = Get-Prop $d 'Sku.Name'
                $dEnc = Get-Prop $d 'Encryption.Type'
            } catch { Log-Err "  Data disk $($dd.Name): $($_.Exception.Message)" }
            $dataDisksList += "$($dd.Name)($($dd.DiskSizeGB)GB/$dSku/LUN$($dd.Lun))"
            $diskInventory.Add([PSCustomObject]@{
                Subscription=$sub.Name; VMName=$vm.Name; DiskName=$dd.Name; Role='Data'
                SizeGB=$dd.DiskSizeGB; SkuType=$dSku; LUN=$dd.Lun; Encryption=$dEnc; Caching=$dd.Caching
            })
        }
        if ($osDisk) {
            $diskInventory.Add([PSCustomObject]@{
                Subscription=$sub.Name; VMName=$vm.Name; DiskName=$osDisk.Name; Role='OS'
                SizeGB=$osDisk.DiskSizeGB; SkuType=$osDiskSku; LUN=$null; Encryption=$osDiskEnc; Caching=$osDisk.Caching
            })
        }

        $powerState=''; $provState=''
        try {
            $powerState = ($vm.Statuses | Where-Object Code -like 'PowerState/*' | Select -First 1).DisplayStatus
            $provState  = ($vm.Statuses | Where-Object Code -like 'ProvisioningState/*' | Select -First 1).DisplayStatus
        } catch {}
        $bkp = $backupItems[$vm.Name.ToLower()]
        $tagsFlat = ''
        if ($vm.Tags) { $tagsFlat = ($vm.Tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '; ' }

        $sqlFromImage = Test-SqlFromImage -vm $vm
        $sqlFromProvider = $sqlVmResources.ContainsKey($vm.Name.ToLower())
        $sqlAzureFlag = $sqlFromImage -or $sqlFromProvider
        $sqlSource = @()
        if ($sqlFromProvider) { $sqlSource += 'SqlVMProvider' }
        if ($sqlFromImage)    { $sqlSource += 'MarketplaceImage' }

        if ($sqlAzureFlag) {
            $sqlImgSku = "$(Get-Prop $vm 'StorageProfile.ImageReference.Offer')/$(Get-Prop $vm 'StorageProfile.ImageReference.Sku')"
            $sqlInventory.Add([PSCustomObject]@{
                Subscription=$sub.Name; VMName=$vm.Name; Hostname=''
                Instance='(Azure detected)'; Edition=$sqlImgSku; Version=''; PatchLevel=''
                ServiceState=$powerState; StartMode=''; Databases=''
                DetectedFrom=($sqlSource -join ',')
            })
            Log-Info "SQL Azure-detected on $($vm.Name) via $($sqlSource -join ',')"
        }

        $hostname=''; $osFull=''; $drives=''; $lastBoot=''; $pendingReboot=''; $domain=''; $sqlSummary=''
        if (-not $SkipRunCommand -and $powerState -eq 'VM running') {
            try {
                if ($vm.StorageProfile.OsDisk.OsType -eq 'Windows') {
                    $rc = Invoke-AzVMRunCommand -ResourceGroupName $vm.ResourceGroupName `
                          -VMName $vm.Name -CommandId 'RunPowerShellScript' `
                          -ScriptString $winScript -EA Stop
                    $stdout = ($rc.Value | Where-Object Code -like 'ComponentStatus/StdOut/*').Message
                    if ($stdout) {
                        try {
                            $json = $stdout | ConvertFrom-Json -EA Stop
                            $hostname = $json.FQDN
                            $osFull   = "$($json.OSName) (Build $($json.OSBuild))"
                            $drives   = $json.Drives
                            $lastBoot = $json.LastBootTime
                            $pendingReboot = $json.PendingReboot
                            $domain   = if ($json.DomainJoined) { $json.Domain } else { 'WORKGROUP' }
                            if ($json.SQL -and $json.SQL -ne 'null' -and $json.SQL -ne '[]') {
                                $sqlDetail = $json.SQL | ConvertFrom-Json -EA SilentlyContinue
                                if ($sqlDetail) {
                                    if ($sqlDetail -isnot [array]) { $sqlDetail = @($sqlDetail) }
                                    $sqlSummary = ($sqlDetail | ForEach-Object { "$($_.Instance)/$($_.Edition)/$($_.Version)" }) -join '; '
                                    foreach ($s in $sqlDetail) {
                                        $sqlInventory.Add([PSCustomObject]@{
                                            Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                            Instance=$s.Instance; Edition=$s.Edition; Version=$s.Version
                                            PatchLevel=$s.PatchLevel; ServiceState=$s.ServiceState
                                            StartMode=$s.StartMode; Databases=$s.Databases; DetectedFrom='InGuest'
                                        })
                                    }
                                    Log-Info "SQL in-guest detected on $($vm.Name): $sqlSummary"
                                }
                            }
                        } catch { Log-Err "  Parse JSON $($vm.Name): $($_.Exception.Message)" }
                    }
                } else {
                    $rc = Invoke-AzVMRunCommand -ResourceGroupName $vm.ResourceGroupName `
                          -VMName $vm.Name -CommandId 'RunShellScript' `
                          -ScriptString $linScript -EA Stop
                    $stdout = ($rc.Value | Where-Object Code -like 'ComponentStatus/StdOut/*').Message
                    if ($stdout) {
                        $sections = @{}; $cur=''
                        foreach ($line in $stdout -split "`n") {
                            if ($line -match '^---(.+)---$') { $cur = $Matches[1]; $sections[$cur]=@() }
                            elseif ($cur) { $sections[$cur] += $line }
                        }
                        $hostname = ($sections['HOSTNAME'] -join '').Trim()
                        $osFull   = (($sections['OS'] | Where-Object {$_ -match 'PRETTY_NAME'}) -replace 'PRETTY_NAME=','').Trim('"',' ')
                        $drives   = ($sections['DRIVES'] -join ' | ').Trim()
                        $lastBoot = ($sections['UPTIME'] -join '').Trim()
                        $pendingReboot = ($sections['PENDINGREBOOT'] -join '').Trim()
                        $sqlText = ($sections['SQL'] -join ' ').Trim()
                        if ($sqlText -and $sqlText -notmatch 'no_mssql') {
                            $sqlSummary = 'mssql-server active'
                            $sqlInventory.Add([PSCustomObject]@{
                                Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                Instance='MSSQL-Linux'; Edition=''; Version=$sqlText
                                PatchLevel=''; ServiceState='active'; StartMode=''
                                Databases=''; DetectedFrom='InGuest'
                            })
                        }
                    }
                }
            } catch { Log-Err "  RunCommand $($vm.Name): $($_.Exception.Message)" }
        } elseif ($SkipRunCommand) {
            Log-Info "Skipped RunCommand on $($vm.Name) (per -SkipRunCommand)"
        } elseif ($powerState -ne 'VM running') {
            Log-Info "Skipped RunCommand on $($vm.Name) (power=$powerState)"
        }

        $availSet = ''
        if ($vm.AvailabilitySetReference) { $availSet = ($vm.AvailabilitySetReference.Id -split '/')[-1] }
        $sqlInstalledFlag = if ($sqlSummary -or $sqlAzureFlag) { 'Yes' } else { 'No' }
        $sqlSummaryFinal = if ($sqlSummary) { $sqlSummary } elseif ($sqlAzureFlag) { "(Azure: $($sqlSource -join ','))" } else { '' }

        $vmInventory.Add([PSCustomObject]@{
            Subscription=$sub.Name; SubscriptionId=$sub.Id; ResourceGroup=$vm.ResourceGroupName
            VMName=$vm.Name; Hostname=$hostname; Location=$vm.Location
            Zone=($vm.Zones -join ','); AvailabilitySet=$availSet
            VMSize=$vm.HardwareProfile.VmSize; CPUCores=$sizeInfo.Cores; RAM_GB=$sizeInfo.MemGB
            MaxDataDisks=$sizeInfo.MaxDD; OSType=$vm.StorageProfile.OsDisk.OsType
            OSImage="$(Get-Prop $vm 'StorageProfile.ImageReference.Publisher')/$(Get-Prop $vm 'StorageProfile.ImageReference.Offer')/$(Get-Prop $vm 'StorageProfile.ImageReference.Sku')"
            OSDetail=$osFull; Domain=$domain; PowerState=$powerState; ProvisioningState=$provState
            PrivateIPs=($privIPs -join ', '); PublicIPs=($pubIPs -join ', ')
            VNet=(($vnets|Select -Unique) -join ', '); Subnet=(($subnets|Select -Unique) -join ', ')
            NSGs=(($nsgs|Select -Unique) -join ', ')
            OSDiskName=(Get-Prop $osDisk 'Name'); OSDiskSizeGB=(Get-Prop $osDisk 'DiskSizeGB')
            OSDiskSku=$osDiskSku; DataDiskCount=@($vm.StorageProfile.DataDisks).Count
            DataDisks=($dataDisksList -join '; '); Drives_InGuest=$drives
            LastBootTime=$lastBoot; PendingReboot=$pendingReboot
            LicenseType=$vm.LicenseType; HybridBenefit=if ($vm.LicenseType){'Yes'}else{'No'}
            ManagedIdentity=(Get-Prop $vm 'Identity.Type')
            BootDiagEnabled=(Get-Prop $vm 'DiagnosticsProfile.BootDiagnostics.Enabled' $false)
            DiskEncryption=$osDiskEnc
            BackupEnabled=if ($bkp){'Yes'}else{'No'}
            BackupPolicy=(Get-Prop $bkp 'ProtectionPolicyName')
            LastBackupStatus=(Get-Prop $bkp 'LastBackupStatus')
            LastBackupTime=(Get-Prop $bkp 'LastBackupTime')
            SQLInstalled=$sqlInstalledFlag; SQLSummary=$sqlSummaryFinal
            SQLDetectedFrom=if ($sqlSource){$sqlSource -join ','}elseif ($sqlSummary){'InGuest'}else{''}
            Tags=$tagsFlat; CreatedTime=$vm.TimeCreated
=======
        # Private IP
        $privIP = ''
        try {
            foreach ($nicId in @($vm.NetworkProfile.NetworkInterfaces.Id)) {
                $nic = Get-AzNetworkInterface -ResourceId $nicId -EA SilentlyContinue
                if ($nic) {
                    foreach ($ipc in $nic.IpConfigurations) {
                        if ($ipc.PrivateIpAddress -and -not $privIP) { $privIP = $ipc.PrivateIpAddress; break }
                    }
                }
                if ($privIP) { break }
            }
        } catch {}

        # Disks - count + type + total storage
        $osDisk = $vm.StorageProfile.OsDisk
        $osDiskType = ''
        $totalStorageGB = 0
        if ($osDisk -and $osDisk.Name) {
            try {
                $osd = Get-AzDisk -ResourceGroupName $vm.ResourceGroupName -DiskName $osDisk.Name -EA Stop
                $osDiskType = Get-Prop $osd 'Sku.Name'
            } catch {}
            $totalStorageGB += [int](Get-Prop $osDisk 'DiskSizeGB' 0)
        }
        $diskCount = 1 + @($vm.StorageProfile.DataDisks).Count
        foreach ($dd in @($vm.StorageProfile.DataDisks)) {
            $totalStorageGB += [int]$dd.DiskSizeGB
        }

        # Power / Tags
        $powerState = ''
        try { $powerState = ($vm.Statuses | Where-Object Code -like 'PowerState/*' | Select -First 1).DisplayStatus } catch {}
        $tagsFlat = ''
        if ($vm.Tags) { $tagsFlat = ($vm.Tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '; ' }

        # ---- In-guest ----
        $hostname=''; $osEdition=''; $osVersion=''; $lastBoot=''; $domain=''
        $sqlInstalled='No'; $sqlInstancesStr=''

        if (-not $SkipRunCommand -and $powerState -eq 'VM running') {
            try {
                if ($vm.StorageProfile.OsDisk.OsType -eq 'Windows') {
                    $rc = Invoke-AzVMRunCommand -ResourceGroupName $vm.ResourceGroupName -VMName $vm.Name `
                          -CommandId 'RunPowerShellScript' -ScriptString $winScript -EA Stop
                    $stdout = ($rc.Value | Where-Object Code -like 'ComponentStatus/StdOut/*').Message
                    if ($stdout) {
                        try {
                            $j = $stdout | ConvertFrom-Json -EA Stop
                            $hostname = $j.FQDN
                            $osEdition = $j.OSEdition
                            $osVersion = $j.OSVersion
                            $lastBoot = $j.LastBootTime
                            $domain = if ($j.Domain) { $j.Domain } else { 'WORKGROUP' }

                            # Drives
                            foreach ($d in @($j.Drives)) {
                                $driveInventory.Add([PSCustomObject]@{
                                    Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                    Drive=$d.Drive; FileSystem=$d.FileSystem
                                    TotalGB=$d.TotalGB; UsedGB=$d.UsedGB
                                    FreeGB=$d.FreeGB; FreePercent=$d.FreePercent
                                })
                            }

                            # SQL services
                            $sqlInstancesList = @($j.SQLInstances)
                            $detailsMap = @{}
                            foreach ($d in @($j.SQLDetails)) { $detailsMap[$d.Instance] = $d }

                            if ($j.SQLServices) {
                                $sqlInstalled = 'Yes'
                                $sqlInstancesStr = ($sqlInstancesList -join ', ')
                                foreach ($svc in @($j.SQLServices)) {
                                    # Match service to instance
                                    $matchInst = ''
                                    if ($svc.ServiceName -eq 'MSSQLSERVER') { $matchInst = 'MSSQLSERVER' }
                                    elseif ($svc.ServiceName -match '^MSSQL\$(.+)$') { $matchInst = $Matches[1] }
                                    $detail = if ($matchInst -and $detailsMap.ContainsKey($matchInst)) { $detailsMap[$matchInst] } else { $null }

                                    $sqlInventory.Add([PSCustomObject]@{
                                        Subscription = $sub.Name
                                        VMName       = $vm.Name
                                        Hostname     = $hostname
                                        Instance     = if ($matchInst) { $matchInst } else { '(shared)' }
                                        Edition      = if ($detail) { $detail.Edition } else { '' }
                                        Version      = if ($detail) { $detail.Version } else { '' }
                                        ProductLevel = if ($detail) { $detail.ProductLevel } else { '' }
                                        MaxMemoryMB  = if ($detail) { $detail.MaxMemoryMB } else { '' }
                                        ServiceName  = $svc.ServiceName
                                        DisplayName  = $svc.DisplayName
                                        ServiceStatus= $svc.Status
                                        StartMode    = $svc.StartMode
                                        ServiceStartTime = $svc.ServiceStartTime
                                        Databases    = if ($detail) { $detail.Databases } else { '' }
                                        DetectedFrom = 'Service+WMI'
                                    })
                                }
                            }
                        } catch { Log-Err "  Parse JSON $($vm.Name): $($_.Exception.Message)" }
                    }
                } else {
                    # Linux
                    $rc = Invoke-AzVMRunCommand -ResourceGroupName $vm.ResourceGroupName -VMName $vm.Name `
                          -CommandId 'RunShellScript' -ScriptString $linScript -EA Stop
                    $stdout = ($rc.Value | Where-Object Code -like 'ComponentStatus/StdOut/*').Message
                    if ($stdout) {
                        $sections = @{}; $cur=''
                        foreach ($line in $stdout -split "`n") {
                            if ($line -match '^---(.+)---$') { $cur = $Matches[1]; $sections[$cur]=@() }
                            elseif ($cur) { $sections[$cur] += $line }
                        }
                        $hostname = ($sections['HOSTNAME'] -join '').Trim()
                        $osEdition = (($sections['OS'] | Where-Object {$_ -match 'PRETTY_NAME'}) -replace 'PRETTY_NAME=','').Trim('"',' ')
                        $osVersion = ($sections['KERNEL'] -join '').Trim()
                        $lastBoot = ($sections['UPTIME'] -join '').Trim()

                        # Drives from df output
                        foreach ($line in $sections['DRIVES']) {
                            $parts = $line -split '\s+' | Where-Object { $_ }
                            if ($parts.Count -ge 7) {
                                $totalGB = [int]($parts[2] -replace 'G','')
                                $usedGB  = [int]($parts[3] -replace 'G','')
                                $freeGB  = [int]($parts[4] -replace 'G','')
                                $pctUsed = [int]($parts[5] -replace '%','')
                                $driveInventory.Add([PSCustomObject]@{
                                    Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                    Drive=$parts[6]; FileSystem=$parts[1]
                                    TotalGB=$totalGB; UsedGB=$usedGB
                                    FreeGB=$freeGB; FreePercent=(100 - $pctUsed)
                                })
                            }
                        }

                        # SQL on Linux
                        $sqlSection = $sections['SQL'] -join "`n"
                        if ($sqlSection -match 'STATUS:active') {
                            $sqlInstalled = 'Yes'
                            $sqlInstancesStr = 'MSSQLSERVER'
                            $sqlStartTime = ''
                            if ($sqlSection -match 'ActiveEnterTimestamp=(.+)') { $sqlStartTime = $Matches[1].Trim() }
                            $sqlVer = ''
                            $verMatch = $sqlSection -match 'Microsoft SQL Server\s+(.+)'
                            if ($verMatch) { $sqlVer = $Matches[1].Trim() }
                            $sqlInventory.Add([PSCustomObject]@{
                                Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                Instance='MSSQLSERVER'; Edition='Linux'; Version=$sqlVer
                                ProductLevel=''; MaxMemoryMB=''
                                ServiceName='mssql-server'; DisplayName='SQL Server (Linux)'
                                ServiceStatus='Running'; StartMode='Automatic'
                                ServiceStartTime=$sqlStartTime; Databases=''
                                DetectedFrom='SystemD'
                            })
                        }
                    }
                }
            } catch { Log-Err "  RunCommand $($vm.Name): $($_.Exception.Message)" }
        } elseif ($SkipRunCommand) {
            Log-Info "Skipped RunCommand on $($vm.Name) (-SkipRunCommand)"
        } elseif ($powerState -ne 'VM running') {
            Log-Info "Skipped RunCommand on $($vm.Name) (power=$powerState)"
        }

        $vmInventory.Add([PSCustomObject]@{
            Subscription   = $sub.Name
            ResourceGroup  = $vm.ResourceGroupName
            VMName         = $vm.Name
            Hostname       = $hostname
            PowerState     = $powerState
            Location       = $vm.Location
            VMSize         = $vm.HardwareProfile.VmSize
            CPUCores       = $sizeInfo.Cores
            RAM_GB         = $sizeInfo.MemGB
            OSType         = $vm.StorageProfile.OsDisk.OsType
            OSEdition      = $osEdition
            OSVersion      = $osVersion
            PrivateIP      = $privIP
            OSDiskType     = $osDiskType
            DiskCount      = $diskCount
            TotalStorageGB = $totalStorageGB
            LastBootTime   = $lastBoot
            Domain         = $domain
            SQLInstalled   = $sqlInstalled
            SQLInstances   = $sqlInstancesStr
            Tags           = $tagsFlat
>>>>>>> Stashed changes
        })
    }
}

<<<<<<< Updated upstream
# ---------- CSV Export ----------
$vmCsv   = Join-Path $OutputPath 'VMs.csv'
$diskCsv = Join-Path $OutputPath 'Disks.csv'
$sqlCsv  = Join-Path $OutputPath 'SQL.csv'
$vmInventory   | Export-Csv -Path $vmCsv   -NoTypeInformation -Encoding UTF8
$diskInventory | Export-Csv -Path $diskCsv -NoTypeInformation -Encoding UTF8
$sqlInventory  | Export-Csv -Path $sqlCsv  -NoTypeInformation -Encoding UTF8

if ($targetVMs.Count -and $notFound.Count) {
    $missing = Join-Path $OutputPath 'NotFound.txt'
    @($notFound) | Sort-Object | Set-Content -Path $missing -Encoding UTF8
    Write-Host "`n!! $($notFound.Count) VM name(s) NOT found. See: $missing" -ForegroundColor Yellow
}

# ---------- Build self-contained Dashboard.html ----------
Write-Host "`n==> Building Dashboard.html..." -ForegroundColor Cyan

$dataObj = [PSCustomObject]@{
    vms = @($vmInventory)
    disks = @($diskInventory)
    sql = @($sqlInventory)
    generated = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    scope = @{
        subscriptions = $subs.Count
        vmFilter = $targetVMs.Count
        subFilter = $targetSubs.Count
        skipRunCommand = [bool]$SkipRunCommand
    }
}
$dataJson = $dataObj | ConvertTo-Json -Depth 10 -Compress
# Safe HTML embedding (prevent </script> injection)
$dataJson = $dataJson -replace '</', '<\/'

$htmlTemplate = @'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Azure VM Inventory</title>
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@300;400;500;600;700;800&family=JetBrains+Mono:wght@400;500;600&display=swap" rel="stylesheet">
<script src="https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js"></script>
<style>
:root {
  --bg:#08090d;--bg-2:#0d0f15;--card:#11141c;--card-2:#161a23;--card-hover:#1c2230;
  --border:#1f2533;--border-2:#2a3142;--text:#e8eaf0;--text-2:#9aa3b8;--text-3:#5b6275;
  --accent:#00d4a8;--accent-2:#00b8e5;--warn:#ffb547;--err:#ff5b6b;--info:#7c8df0;
  --grad-1:linear-gradient(135deg,#00d4a8 0%,#00b8e5 100%);
  --grad-2:linear-gradient(135deg,#7c8df0 0%,#b06ef5 100%);
  --grad-3:linear-gradient(135deg,#ffb547 0%,#ff7a5b 100%);
  --grad-4:linear-gradient(135deg,#ff5b6b 0%,#d04ddb 100%);
}
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:var(--bg);color:var(--text);font-family:'Inter',-apple-system,sans-serif;-webkit-font-smoothing:antialiased}
body{background-image:radial-gradient(ellipse 80% 50% at 20% 0%,rgba(0,212,168,0.08),transparent 50%),radial-gradient(ellipse 60% 50% at 90% 30%,rgba(124,141,240,0.06),transparent 50%);min-height:100vh}
.mono{font-family:'JetBrains Mono',monospace}

header{display:flex;align-items:center;justify-content:space-between;padding:18px 32px;background:rgba(8,9,13,0.7);border-bottom:1px solid var(--border);backdrop-filter:blur(20px);position:sticky;top:0;z-index:100}
.brand{display:flex;align-items:center;gap:14px}
.brand-logo{width:36px;height:36px;border-radius:9px;background:var(--grad-1);display:grid;place-items:center;box-shadow:0 8px 24px rgba(0,212,168,0.25),inset 0 1px 0 rgba(255,255,255,0.15)}
.brand-logo svg{width:18px;height:18px;color:#052e1f}
.brand h1{font-size:15px;font-weight:600;letter-spacing:-0.2px}
.brand-sub{font-size:11px;color:var(--text-3);margin-top:1px;font-weight:500}
.header-right{display:flex;align-items:center;gap:12px}
.status-chip{display:flex;align-items:center;gap:8px;padding:6px 12px;background:var(--card);border:1px solid var(--border);border-radius:100px;font-size:12px;color:var(--text-2)}
.status-dot{width:6px;height:6px;border-radius:50%;background:var(--accent);box-shadow:0 0 0 3px rgba(0,212,168,0.15);animation:pulse 2s infinite}
@keyframes pulse{0%,100%{box-shadow:0 0 0 3px rgba(0,212,168,0.15)}50%{box-shadow:0 0 0 6px rgba(0,212,168,0.05)}}
.btn{padding:8px 16px;border-radius:7px;font-size:13px;font-weight:500;border:1px solid var(--border-2);background:var(--card);color:var(--text);cursor:pointer;font-family:inherit;transition:all 0.15s;display:inline-flex;align-items:center;gap:6px}
.btn:hover{border-color:var(--accent);background:var(--card-2)}
.btn-primary{background:var(--grad-1);color:#04211a;border:none;font-weight:600}
.icon{width:14px;height:14px}

main{padding:28px 32px 80px;max-width:1600px;margin:0 auto}

.section-label{font-size:10px;font-weight:600;color:var(--text-3);letter-spacing:1.5px;text-transform:uppercase;margin-bottom:12px;display:flex;align-items:center;gap:10px}
.section-label::after{content:'';flex:1;height:1px;background:var(--border)}

.gen-info{display:inline-flex;align-items:center;gap:6px;padding:5px 11px;background:rgba(0,212,168,0.08);border:1px solid rgba(0,212,168,0.2);border-radius:6px;font-size:11px;color:var(--accent);margin-bottom:24px;font-family:'JetBrains Mono',monospace}

.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:14px;margin-bottom:32px}
.kpi{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:20px;position:relative;overflow:hidden;transition:all 0.2s}
.kpi:hover{border-color:var(--border-2);transform:translateY(-2px)}
.kpi::before{content:'';position:absolute;top:0;left:0;right:0;height:1px;background:var(--grad,var(--grad-1));opacity:0.7}
.kpi-icon-wrap{width:32px;height:32px;border-radius:8px;display:grid;place-items:center;margin-bottom:14px;background:var(--icon-bg,rgba(0,212,168,0.1));color:var(--icon-fg,var(--accent))}
.kpi-icon-wrap svg{width:16px;height:16px}
.kpi-label{font-size:11px;color:var(--text-2);margin-bottom:6px;font-weight:500}
.kpi-value{font-size:30px;font-weight:700;letter-spacing:-1px;display:flex;align-items:baseline;gap:4px}
.kpi-unit{font-size:14px;color:var(--text-2);font-weight:500}
.kpi-sub{font-size:11px;color:var(--text-3);margin-top:8px}

.filter-bar{display:flex;gap:12px;flex-wrap:wrap;padding:14px 16px;background:var(--card);border:1px solid var(--border);border-radius:12px;margin-bottom:24px;align-items:end;position:sticky;top:76px;z-index:50;backdrop-filter:blur(8px)}
.filter-group{display:flex;flex-direction:column;gap:6px;min-width:140px}
.filter-group label{font-size:10px;color:var(--text-3);font-weight:600;letter-spacing:1px;text-transform:uppercase}
.filter-group select,.filter-group input{background:var(--bg-2);border:1px solid var(--border);color:var(--text);padding:8px 10px;border-radius:7px;font-family:inherit;font-size:13px}
.filter-group select:focus,.filter-group input:focus{outline:none;border-color:var(--accent)}
.filter-actions{margin-left:auto;display:flex;gap:8px;align-items:end}

.card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:22px;transition:border-color 0.2s}
.card:hover{border-color:var(--border-2)}
.card-header{display:flex;justify-content:space-between;align-items:flex-start;margin-bottom:20px}
.card-title{font-size:14px;font-weight:600}
.card-subtitle{font-size:12px;color:var(--text-2);margin-top:3px}
.card-meta{font-size:11px;color:var(--text-3);font-family:'JetBrains Mono',monospace}

.charts-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:16px;margin-bottom:32px}
.chart-wrap{position:relative;height:260px}

.insights-row{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:16px;margin-bottom:32px}
.insight-card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:20px;position:relative}
.insight-card.warn{border-color:rgba(255,181,71,0.3);background:linear-gradient(135deg,rgba(255,181,71,0.04),transparent)}
.insight-card.err{border-color:rgba(255,91,107,0.3);background:linear-gradient(135deg,rgba(255,91,107,0.04),transparent)}
.insight-card.ok{border-color:rgba(0,212,168,0.3);background:linear-gradient(135deg,rgba(0,212,168,0.04),transparent)}
.insight-num{font-size:36px;font-weight:800;letter-spacing:-1.5px;line-height:1;margin-bottom:8px}
.insight-num.warn{color:var(--warn)}.insight-num.err{color:var(--err)}.insight-num.ok{color:var(--accent)}.insight-num.neutral{color:var(--text)}
.insight-title{font-size:14px;font-weight:600;margin-bottom:4px}
.insight-desc{font-size:12px;color:var(--text-2)}

.section-tabs{background:var(--card);border:1px solid var(--border);border-radius:12px;overflow:hidden}
.tab-bar{display:flex;border-bottom:1px solid var(--border);padding:0 8px;gap:2px;flex-wrap:wrap}
.tab{padding:14px 18px;cursor:pointer;font-size:13px;font-weight:500;color:var(--text-2);border-bottom:2px solid transparent;transition:all 0.15s;display:flex;align-items:center;gap:8px}
.tab:hover{color:var(--text)}
.tab.active{color:var(--text);border-bottom-color:var(--accent)}
.tab-badge{background:var(--bg-2);padding:2px 7px;border-radius:10px;font-size:10px;font-family:'JetBrains Mono',monospace;color:var(--text-2);font-weight:600}
.tab.active .tab-badge{background:rgba(0,212,168,0.15);color:var(--accent)}
.tab-content{padding:20px}

.table-controls{display:flex;gap:12px;margin-bottom:14px;flex-wrap:wrap;align-items:center}
.search-input{flex:1;min-width:240px;background:var(--bg-2);border:1px solid var(--border);color:var(--text);padding:9px 12px 9px 36px;border-radius:8px;font-size:13px;font-family:inherit;background-image:url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16' viewBox='0 0 24 24' fill='none' stroke='%235b6275' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><circle cx='11' cy='11' r='8'/><path d='m21 21-4.3-4.3'/></svg>");background-repeat:no-repeat;background-position:12px center}
.search-input:focus{outline:none;border-color:var(--accent)}
.table-wrap{overflow-x:auto;border-radius:8px;border:1px solid var(--border);max-height:580px;overflow-y:auto;background:var(--bg-2)}
table{width:100%;border-collapse:collapse;font-size:13px}
thead{position:sticky;top:0;z-index:1;background:var(--card-2)}
th{text-align:left;padding:11px 14px;font-weight:600;font-size:10px;text-transform:uppercase;letter-spacing:1px;color:var(--text-3);border-bottom:1px solid var(--border);white-space:nowrap;cursor:pointer;user-select:none;transition:color 0.15s}
th:hover{color:var(--accent)}
th .sort-arrow{margin-left:4px;opacity:0.5;font-size:9px}
td{padding:11px 14px;border-bottom:1px solid var(--border);white-space:nowrap;color:var(--text-2)}
td.primary{color:var(--text);font-weight:500}
td .mono{font-family:'JetBrains Mono',monospace;font-size:12px}
tbody tr{transition:background 0.1s}
tbody tr:hover{background:var(--card-hover)}
tbody tr:hover td{color:var(--text)}

.pill{display:inline-flex;align-items:center;gap:5px;padding:3px 9px;border-radius:5px;font-size:11px;font-weight:600}
.pill::before{content:'';width:5px;height:5px;border-radius:50%;background:currentColor}
.pill-ok{background:rgba(0,212,168,0.12);color:var(--accent)}
.pill-warn{background:rgba(255,181,71,0.12);color:var(--warn)}
.pill-err{background:rgba(255,91,107,0.12);color:var(--err)}
.pill-info{background:rgba(124,141,240,0.12);color:var(--info)}
.pill-neutral{background:rgba(154,163,184,0.1);color:var(--text-2)}
.pill-neutral::before{display:none}

.empty-state{padding:60px 20px;text-align:center;color:var(--text-3)}
.empty-state svg{width:40px;height:40px;margin-bottom:16px;opacity:0.5}
.empty-state h3{font-size:15px;color:var(--text-2);margin-bottom:6px;font-weight:500}
.empty-state p{font-size:13px;max-width:380px;margin:0 auto}

footer{padding:28px 32px;text-align:center;font-size:12px;color:var(--text-3)}
footer .mono{color:var(--text-2)}

@media (max-width:768px){main{padding:16px}header{padding:14px 16px}.kpi{padding:14px}.kpi-value{font-size:24px}.filter-bar{position:relative;top:auto}}
</style>
</head>
<body>

<header>
  <div class="brand">
    <div class="brand-logo">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
        <rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/>
        <rect x="3" y="14" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/>
      </svg>
    </div>
    <div>
      <h1>Azure VM Inventory</h1>
      <div class="brand-sub">Operations Console</div>
    </div>
  </div>
  <div class="header-right">
    <div class="status-chip">
      <span class="status-dot"></span>
      <span id="statusText">Loading...</span>
    </div>
  </div>
</header>

<main>
  <div class="gen-info" id="genInfo"></div>

  <div class="section-label">Overview</div>
  <div class="kpi-grid" id="kpiGrid"></div>

  <div class="filter-bar">
    <div class="filter-group"><label>Subscription</label><select id="fSub"><option value="">All</option></select></div>
    <div class="filter-group"><label>Environment</label><select id="fEnv"><option value="">All</option></select></div>
    <div class="filter-group"><label>OS</label><select id="fOS"><option value="">All</option></select></div>
    <div class="filter-group"><label>State</label><select id="fPower"><option value="">All</option></select></div>
    <div class="filter-group"><label>Region</label><select id="fLoc"><option value="">All</option></select></div>
    <div class="filter-actions">
      <button class="btn" id="clearFilters">Clear</button>
      <button class="btn btn-primary" id="exportCsv">
        <svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>
        Export
      </button>
    </div>
  </div>

  <div class="section-label">Health Insights</div>
  <div class="insights-row" id="insightsRow"></div>

  <div class="section-label">Distribution</div>
  <div class="charts-grid">
    <div class="card"><div class="card-header"><div><div class="card-title">Regional footprint</div><div class="card-subtitle">VMs per Azure region</div></div></div><div class="chart-wrap"><canvas id="chartRegion"></canvas></div></div>
    <div class="card"><div class="card-header"><div><div class="card-title">Top VM SKUs</div><div class="card-subtitle">Most-used compute sizes</div></div></div><div class="chart-wrap"><canvas id="chartSize"></canvas></div></div>
    <div class="card"><div class="card-header"><div><div class="card-title">Operating systems</div><div class="card-subtitle">Windows vs Linux split</div></div></div><div class="chart-wrap"><canvas id="chartOS"></canvas></div></div>
    <div class="card"><div class="card-header"><div><div class="card-title">Power state</div><div class="card-subtitle">Running vs stopped</div></div></div><div class="chart-wrap"><canvas id="chartPower"></canvas></div></div>
    <div class="card"><div class="card-header"><div><div class="card-title">Backup protection</div><div class="card-subtitle">VMs covered by Azure Backup</div></div></div><div class="chart-wrap"><canvas id="chartBackup"></canvas></div></div>
    <div class="card"><div class="card-header"><div><div class="card-title">Storage leaders</div><div class="card-subtitle">Top 10 VMs by total GB</div></div><div class="card-meta">GB</div></div><div class="chart-wrap"><canvas id="chartStorage"></canvas></div></div>
  </div>

  <div class="section-label">Detail</div>
  <div class="section-tabs">
    <div class="tab-bar">
      <div class="tab active" data-tab="vms">Virtual Machines <span class="tab-badge" id="badge-vms">0</span></div>
      <div class="tab" data-tab="disks">Disks <span class="tab-badge" id="badge-disks">0</span></div>
      <div class="tab" data-tab="sql">SQL Instances <span class="tab-badge" id="badge-sql">0</span></div>
    </div>
    <div class="tab-content" id="tab-vms">
      <div class="table-controls"><input class="search-input" id="searchVm" placeholder="Search by name, hostname, IP, region, tag..." /></div>
      <div class="table-wrap"><table id="vmTable"></table></div>
    </div>
    <div class="tab-content hidden" id="tab-disks" style="display:none"><div class="table-wrap"><table id="diskTable"></table></div></div>
    <div class="tab-content hidden" id="tab-sql" style="display:none"><div class="table-wrap"><table id="sqlTable"></table></div></div>
  </div>
</main>

<footer>Generated by Get-AzureVMInventory.ps1 &middot; <span class="mono">100% offline / no data leaves this file</span></footer>

<script>
const EMBEDDED = __DATA__;
const state = { vms: EMBEDDED.vms || [], disks: EMBEDDED.disks || [], sql: EMBEDDED.sql || [], charts: {}, sort: { col: null, dir: 1 } };
const COLORS = { emerald:'#00d4a8', sky:'#00b8e5', violet:'#7c8df0', purple:'#b06ef5', amber:'#ffb547', orange:'#ff7a5b', rose:'#ff5b6b', pink:'#d04ddb', lime:'#9be36e', teal:'#3dd5c5' };
const PALETTE = Object.values(COLORS);
Chart.defaults.color = '#9aa3b8'; Chart.defaults.borderColor = '#1f2533'; Chart.defaults.font.family = "'Inter',sans-serif"; Chart.defaults.font.size = 11;

=======
# ---------- Export CSVs ----------
$vmCsv     = Join-Path $OutputPath 'VMs.csv'
$driveCsv  = Join-Path $OutputPath 'Drives.csv'
$sqlCsv    = Join-Path $OutputPath 'SQL.csv'
$vmInventory    | Export-Csv -Path $vmCsv    -NoTypeInformation -Encoding UTF8
$driveInventory | Export-Csv -Path $driveCsv -NoTypeInformation -Encoding UTF8
$sqlInventory   | Export-Csv -Path $sqlCsv   -NoTypeInformation -Encoding UTF8

if ($targetVMs.Count -and $notFound.Count) {
    @($notFound) | Sort-Object | Set-Content -Path (Join-Path $OutputPath 'NotFound.txt') -Encoding UTF8
}

# ---------- Build Dashboard.html (LIGHT theme) ----------
Write-Host "`n==> Generating Dashboard.html ..." -ForegroundColor Cyan
function To-JsonArray($list) {
    if ($null -eq $list -or $list.Count -eq 0) { return '[]' }
    $j = $list | ConvertTo-Json -Depth 5 -Compress
    if ($j -notlike '[*') { $j = "[$j]" }
    return $j.Replace('</','<\/')
}
$vmJson    = To-JsonArray $vmInventory
$driveJson = To-JsonArray $driveInventory
$sqlJson   = To-JsonArray $sqlInventory
$genAt     = (Get-Date).ToString('yyyy-MM-dd HH:mm')
$subList   = ($subs | ForEach-Object { $_.Name }) -join ', '

$htmlTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8"/><meta name="viewport" content="width=device-width,initial-scale=1.0"/>
<title>Azure VM Inventory</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=JetBrains+Mono:wght@400;500&display=swap" rel="stylesheet">
<script src="https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js"></script>
<style>
:root{
  --bg:#f8fafc;--surface:#ffffff;--surface-hover:#f8fafc;
  --border:#e2e8f0;--border-2:#cbd5e1;
  --text:#0f172a;--text-2:#475569;--text-3:#94a3b8;
  --primary:#4f46e5;--primary-2:#6366f1;
  --success:#059669;--warning:#d97706;--error:#dc2626;--info:#2563eb;
  --shadow-sm:0 1px 2px rgba(15,23,42,.04);
  --shadow:0 1px 3px rgba(15,23,42,.06),0 1px 2px rgba(15,23,42,.04);
  --shadow-md:0 4px 12px rgba(15,23,42,.08);
}
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:var(--bg);color:var(--text);font-family:'Inter',-apple-system,sans-serif;-webkit-font-smoothing:antialiased;font-feature-settings:'cv11'}
.mono{font-family:'JetBrains Mono',monospace}
header{display:flex;align-items:center;justify-content:space-between;padding:18px 32px;background:rgba(255,255,255,.85);border-bottom:1px solid var(--border);backdrop-filter:blur(12px);position:sticky;top:0;z-index:100}
.brand{display:flex;align-items:center;gap:14px}
.brand-logo{width:38px;height:38px;border-radius:10px;background:linear-gradient(135deg,#4f46e5,#0891b2);display:grid;place-items:center;box-shadow:0 4px 12px rgba(79,70,229,.25)}
.brand-logo svg{width:18px;height:18px;color:#fff}
.brand h1{font-size:15px;font-weight:600;color:var(--text);letter-spacing:-.2px}
.brand-sub{font-size:11px;color:var(--text-3);margin-top:2px;font-weight:500}
.header-right{display:flex;align-items:center;gap:12px}
.status-chip{display:flex;align-items:center;gap:8px;padding:6px 12px;background:var(--surface);border:1px solid var(--border);border-radius:100px;font-size:12px;color:var(--text-2);box-shadow:var(--shadow-sm)}
.status-dot{width:6px;height:6px;border-radius:50%;background:var(--success);box-shadow:0 0 0 3px rgba(5,150,105,.15);animation:pulse 2s infinite}
@keyframes pulse{0%,100%{box-shadow:0 0 0 3px rgba(5,150,105,.15)}50%{box-shadow:0 0 0 6px rgba(5,150,105,.05)}}
.btn{padding:8px 16px;border-radius:8px;font-size:13px;font-weight:500;border:1px solid var(--border);background:var(--surface);color:var(--text);cursor:pointer;font-family:inherit;display:inline-flex;align-items:center;gap:6px;box-shadow:var(--shadow-sm);transition:all .15s}
.btn:hover{border-color:var(--border-2);background:var(--surface-hover)}
.btn-primary{background:var(--primary);color:#fff;border-color:var(--primary);box-shadow:0 2px 4px rgba(79,70,229,.2)}
.btn-primary:hover{background:var(--primary-2);border-color:var(--primary-2)}
.icon{width:14px;height:14px}
main{padding:28px 32px 80px;max-width:1600px;margin:0 auto}
.section-label{font-size:11px;font-weight:600;color:var(--text-3);letter-spacing:1px;text-transform:uppercase;margin-bottom:14px}
.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:14px;margin-bottom:32px}
.kpi{background:var(--surface);border:1px solid var(--border);border-radius:12px;padding:20px;box-shadow:var(--shadow-sm);transition:all .15s;position:relative;overflow:hidden}
.kpi:hover{box-shadow:var(--shadow-md);transform:translateY(-1px)}
.kpi::before{content:'';position:absolute;top:0;left:0;right:0;height:3px;background:var(--accent,var(--primary))}
.kpi-icon-wrap{width:34px;height:34px;border-radius:8px;display:grid;place-items:center;margin-bottom:14px;background:var(--icon-bg);color:var(--icon-fg)}
.kpi-icon-wrap svg{width:17px;height:17px}
.kpi-label{font-size:12px;color:var(--text-2);margin-bottom:6px;font-weight:500}
.kpi-value{font-size:28px;font-weight:700;letter-spacing:-.8px;color:var(--text);display:flex;align-items:baseline;gap:4px}
.kpi-unit{font-size:14px;color:var(--text-3);font-weight:500}
.kpi-sub{font-size:12px;color:var(--text-3);margin-top:8px}
.filter-bar{display:flex;gap:12px;flex-wrap:wrap;padding:14px 16px;background:var(--surface);border:1px solid var(--border);border-radius:12px;margin-bottom:24px;align-items:end;box-shadow:var(--shadow-sm);position:sticky;top:76px;z-index:50}
.filter-group{display:flex;flex-direction:column;gap:6px;min-width:140px}
.filter-group label{font-size:11px;color:var(--text-3);font-weight:600;letter-spacing:.5px;text-transform:uppercase}
.filter-group select{background:var(--surface);border:1px solid var(--border);color:var(--text);padding:8px 10px;border-radius:7px;font-family:inherit;font-size:13px;cursor:pointer}
.filter-group select:focus{outline:none;border-color:var(--primary);box-shadow:0 0 0 3px rgba(79,70,229,.1)}
.filter-actions{margin-left:auto;display:flex;gap:8px}
.insights-row{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:16px;margin-bottom:32px}
.insight-card{background:var(--surface);border:1px solid var(--border);border-radius:12px;padding:20px;box-shadow:var(--shadow-sm)}
.insight-card.warn{border-color:#fde68a;background:#fffbeb}
.insight-card.err{border-color:#fecaca;background:#fef2f2}
.insight-card.ok{border-color:#a7f3d0;background:#f0fdf4}
.insight-num{font-size:34px;font-weight:700;letter-spacing:-1px;line-height:1;margin-bottom:8px;color:var(--text)}
.insight-num.warn{color:#b45309}.insight-num.err{color:#b91c1c}.insight-num.ok{color:#047857}
.insight-title{font-size:14px;font-weight:600;margin-bottom:4px;color:var(--text)}
.insight-desc{font-size:12px;color:var(--text-2);line-height:1.4}
.card{background:var(--surface);border:1px solid var(--border);border-radius:12px;padding:22px;box-shadow:var(--shadow-sm)}
.card-header{display:flex;justify-content:space-between;margin-bottom:20px}
.card-title{font-size:14px;font-weight:600;color:var(--text)}
.card-subtitle{font-size:12px;color:var(--text-2);margin-top:3px}
.charts-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:16px;margin-bottom:32px}
.chart-wrap{position:relative;height:260px}
.section-tabs{background:var(--surface);border:1px solid var(--border);border-radius:12px;overflow:hidden;box-shadow:var(--shadow-sm)}
.tab-bar{display:flex;border-bottom:1px solid var(--border);padding:0 8px;gap:2px;overflow-x:auto;background:#fafbfc}
.tab{padding:14px 18px;cursor:pointer;font-size:13px;font-weight:500;color:var(--text-2);border-bottom:2px solid transparent;display:flex;align-items:center;gap:8px;white-space:nowrap;transition:color .15s}
.tab:hover{color:var(--text)}
.tab.active{color:var(--primary);border-bottom-color:var(--primary);background:var(--surface)}
.tab-badge{background:#e2e8f0;padding:2px 8px;border-radius:10px;font-size:10px;font-family:'JetBrains Mono',monospace;color:var(--text-2);font-weight:600}
.tab.active .tab-badge{background:rgba(79,70,229,.1);color:var(--primary)}
.tab-content{padding:20px}
.search-input{flex:1;min-width:240px;background:var(--surface);border:1px solid var(--border);color:var(--text);padding:9px 12px 9px 36px;border-radius:8px;font-size:13px;font-family:inherit;margin-bottom:14px;background-image:url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16' viewBox='0 0 24 24' fill='none' stroke='%2394a3b8' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><circle cx='11' cy='11' r='8'/><path d='m21 21-4.3-4.3'/></svg>");background-repeat:no-repeat;background-position:12px center}
.search-input:focus{outline:none;border-color:var(--primary);box-shadow:0 0 0 3px rgba(79,70,229,.1)}
.table-wrap{overflow-x:auto;border-radius:8px;border:1px solid var(--border);max-height:580px;overflow-y:auto;background:var(--surface)}
table{width:100%;border-collapse:collapse;font-size:13px}
thead{position:sticky;top:0;z-index:1;background:#f8fafc}
th{text-align:left;padding:11px 14px;font-weight:600;font-size:10px;text-transform:uppercase;letter-spacing:1px;color:var(--text-2);border-bottom:1px solid var(--border);white-space:nowrap;cursor:pointer;transition:color .15s}
th:hover{color:var(--primary)}
td{padding:11px 14px;border-bottom:1px solid #f1f5f9;white-space:nowrap;color:var(--text-2)}
td.primary{color:var(--text);font-weight:500}
td .mono{font-family:'JetBrains Mono',monospace;font-size:12px;color:var(--text)}
tbody tr:hover{background:#fafbfc}
tbody tr:hover td{color:var(--text)}
.pill{display:inline-flex;align-items:center;gap:5px;padding:3px 9px;border-radius:5px;font-size:11px;font-weight:600}
.pill::before{content:'';width:5px;height:5px;border-radius:50%;background:currentColor}
.pill-ok{background:#d1fae5;color:#047857}
.pill-warn{background:#fef3c7;color:#92400e}
.pill-err{background:#fee2e2;color:#991b1b}
.pill-info{background:#dbeafe;color:#1e40af}
.pill-neutral{background:#f1f5f9;color:#475569}
.pill-neutral::before{display:none}
.bar-mini{display:inline-block;width:60px;height:6px;background:#f1f5f9;border-radius:3px;overflow:hidden;vertical-align:middle;margin-right:6px}
.bar-mini-fill{height:100%;border-radius:3px}
.empty-state{padding:60px 20px;text-align:center;color:var(--text-3)}
.empty-state h3{font-size:15px;color:var(--text-2);margin-bottom:6px;font-weight:600}
.empty-state p{font-size:13px;max-width:420px;margin:0 auto;line-height:1.5}
footer{padding:28px 32px;text-align:center;font-size:12px;color:var(--text-3)}
</style></head><body>
<header>
<div class="brand">
<div class="brand-logo"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5"><rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/></svg></div>
<div><h1>Azure VM Inventory</h1><div class="brand-sub">Generated __GENERATED__ &middot; __SUB_LIST__</div></div>
</div>
<div class="header-right">
<div class="status-chip"><span class="status-dot"></span><span>__VM_COUNT__ VMs scanned</span></div>
<button class="btn btn-primary" id="exportCsv"><svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>Export</button>
</div>
</header>
<main>
<div class="section-label">Overview</div>
<div class="kpi-grid" id="kpiGrid"></div>
<div class="filter-bar">
<div class="filter-group"><label>Subscription</label><select id="fSub"><option value="">All</option></select></div>
<div class="filter-group"><label>Environment</label><select id="fEnv"><option value="">All</option></select></div>
<div class="filter-group"><label>OS</label><select id="fOS"><option value="">All</option></select></div>
<div class="filter-group"><label>State</label><select id="fPower"><option value="">All</option></select></div>
<div class="filter-group"><label>Region</label><select id="fLoc"><option value="">All</option></select></div>
<div class="filter-actions"><button class="btn" id="clearFilters">Clear filters</button></div>
</div>
<div class="section-label">Health insights</div>
<div class="insights-row" id="insightsRow"></div>
<div class="section-label">Distribution</div>
<div class="charts-grid">
<div class="card"><div class="card-header"><div><div class="card-title">VMs by region</div><div class="card-subtitle">Geographic footprint</div></div></div><div class="chart-wrap"><canvas id="chartRegion"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Top VM sizes</div><div class="card-subtitle">Most used SKUs</div></div></div><div class="chart-wrap"><canvas id="chartSize"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Operating systems</div><div class="card-subtitle">Windows vs Linux</div></div></div><div class="chart-wrap"><canvas id="chartOS"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Power state</div><div class="card-subtitle">Running vs stopped</div></div></div><div class="chart-wrap"><canvas id="chartPower"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Disk types</div><div class="card-subtitle">OS disk SKU distribution</div></div></div><div class="chart-wrap"><canvas id="chartDiskType"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Storage leaders</div><div class="card-subtitle">Top 10 by total GB</div></div></div><div class="chart-wrap"><canvas id="chartStorage"></canvas></div></div>
</div>
<div class="section-label">Detail</div>
<div class="section-tabs">
<div class="tab-bar">
<div class="tab active" data-tab="vms">Virtual machines<span class="tab-badge" id="badge-vms">0</span></div>
<div class="tab" data-tab="drives">Drives<span class="tab-badge" id="badge-drives">0</span></div>
<div class="tab" data-tab="sql">SQL services<span class="tab-badge" id="badge-sql">0</span></div>
</div>
<div class="tab-content" id="tab-vms">
<input class="search-input" id="searchVm" placeholder="Search VMs by name, hostname, IP, size, OS, tag..."/>
<div class="table-wrap"><table id="vmTable"></table></div>
</div>
<div class="tab-content" id="tab-drives" style="display:none">
<input class="search-input" id="searchDrive" placeholder="Search drives by VM, mount, file system..."/>
<div class="table-wrap"><table id="driveTable"></table></div>
</div>
<div class="tab-content" id="tab-sql" style="display:none">
<input class="search-input" id="searchSql" placeholder="Search SQL by VM, instance, edition, service..."/>
<div class="table-wrap"><table id="sqlTable"></table></div>
</div>
</div>
</main>
<footer>Generated locally &middot; All data embedded in this file &middot; No network calls for data</footer>
<script>
const EMBEDDED_VMS=__VMS__;const EMBEDDED_DRIVES=__DRIVES__;const EMBEDDED_SQL=__SQL__;
const state={vms:EMBEDDED_VMS,drives:EMBEDDED_DRIVES,sql:EMBEDDED_SQL,charts:{},sort:{col:null,dir:1}};
const COLORS=['#4f46e5','#0891b2','#059669','#d97706','#dc2626','#7c3aed','#0ea5e9','#db2777','#65a30d','#ea580c'];
Chart.defaults.color='#475569';Chart.defaults.borderColor='#e2e8f0';Chart.defaults.font.family="'Inter',sans-serif";Chart.defaults.font.size=11;
>>>>>>> Stashed changes
function num(v){const n=parseFloat(v);return isNaN(n)?0:n}
function bool(v){if(v===true)return true;if(v===false)return false;const s=String(v).toLowerCase().trim();return s==='true'||s==='yes'||s==='1'}
function getEnv(t){if(!t)return'untagged';const m=String(t).match(/env\s*=\s*([^;,]+)/i);return m?m[1].trim().toLowerCase():'untagged'}
function uniq(a){return[...new Set(a.filter(v=>v!==''&&v!=null))].sort()}
<<<<<<< Updated upstream
function fmt(n){return n==null||isNaN(n)?'-':Number(n).toLocaleString()}
function fill(id,vals){const s=document.getElementById(id);while(s.options.length>1)s.remove(1);vals.forEach(v=>{const o=document.createElement('option');o.value=v;o.textContent=v;s.appendChild(o)})}
function vmStorage(r){let t=num(r.OSDiskSizeGB);for(const m of String(r.DataDisks||'').matchAll(/\((\d+(?:\.\d+)?)GB/g))t+=num(m[1]);return t}

// Auto-detect SQL from image
state.vms.forEach(v => {
  const img = String(v.OSImage||'').toLowerCase();
  if (!bool(v.SQLInstalled) && (img.includes('sqlserver') || img.includes('mssql'))) {
    v.SQLInstalled = 'Yes';
    v.SQLSummary = v.SQLSummary || '(Detected from image)';
  }
});

document.getElementById('statusText').textContent = state.vms.length + ' VMs';
document.getElementById('genInfo').innerHTML = '&#x25CF; Data captured ' + (EMBEDDED.generated || 'unknown') + ' &middot; ' + (EMBEDDED.scope?.subscriptions || 0) + ' subscription(s) scanned' + (EMBEDDED.scope?.skipRunCommand ? ' &middot; in-guest scan skipped' : '');

fill('fSub', uniq(state.vms.map(v=>v.Subscription)));
fill('fEnv', uniq(state.vms.map(v=>getEnv(v.Tags))));
fill('fOS', uniq(state.vms.map(v=>v.OSType)));
fill('fPower', uniq(state.vms.map(v=>v.PowerState)));
fill('fLoc', uniq(state.vms.map(v=>v.Location)));

['fSub','fEnv','fOS','fPower','fLoc'].forEach(id => document.getElementById(id).addEventListener('change', renderAll));
document.getElementById('clearFilters').addEventListener('click', () => {
  ['fSub','fEnv','fOS','fPower','fLoc'].forEach(id => document.getElementById(id).value = '');
  document.getElementById('searchVm').value = '';
  renderAll();
});
document.getElementById('searchVm').addEventListener('input', renderTable);
document.getElementById('exportCsv').addEventListener('click', exportFiltered);
document.querySelectorAll('.tab').forEach(t => t.addEventListener('click', () => {
  document.querySelectorAll('.tab').forEach(x => x.classList.remove('active'));
  t.classList.add('active');
  ['vms','disks','sql'].forEach(n => document.getElementById('tab-' + n).style.display = (n === t.dataset.tab) ? '' : 'none');
}));

function filtered() {
  const f = { sub:document.getElementById('fSub').value, env:document.getElementById('fEnv').value, os:document.getElementById('fOS').value, power:document.getElementById('fPower').value, loc:document.getElementById('fLoc').value };
  return state.vms.filter(v =>
    (!f.sub || v.Subscription === f.sub) && (!f.env || getEnv(v.Tags) === f.env) &&
    (!f.os || v.OSType === f.os) && (!f.power || v.PowerState === f.power) && (!f.loc || v.Location === f.loc));
}

function renderKPIs(rows) {
  const total=rows.length, running=rows.filter(r=>/running/i.test(r.PowerState)).length;
  const cpu=rows.reduce((s,r)=>s+num(r.CPUCores),0), ram=rows.reduce((s,r)=>s+num(r.RAM_GB),0);
  const storage=rows.reduce((s,r)=>s+vmStorage(r),0);
  const sql=rows.filter(r=>bool(r.SQLInstalled)).length;
  const backup=rows.filter(r=>bool(r.BackupEnabled)).length;
  const pct=total?Math.round(backup/total*100):0;
  const ic={server:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="2" width="20" height="8" rx="2"/><rect x="2" y="14" width="20" height="8" rx="2"/><line x1="6" y1="6" x2="6.01" y2="6"/><line x1="6" y1="18" x2="6.01" y2="18"/></svg>',
    cpu:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="4" y="4" width="16" height="16" rx="2"/><rect x="9" y="9" width="6" height="6"/></svg>',
    ram:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M6 19V5h12v14"/><line x1="6" y1="9" x2="18" y2="9"/></svg>',
    disk:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/></svg>',
    sql:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/></svg>',
    shield:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/></svg>'};
  const cm={emerald:['rgba(0,212,168,0.12)','#00d4a8'],sky:['rgba(0,184,229,0.12)','#00b8e5'],violet:['rgba(124,141,240,0.12)','#7c8df0'],amber:['rgba(255,181,71,0.12)','#ffb547'],rose:['rgba(255,91,107,0.12)','#ff5b6b']};
  const kpis=[
    {l:'Total VMs',v:total,s:running+' active',i:ic.server,c:'emerald',g:'var(--grad-1)'},
    {l:'vCPU Cores',v:fmt(cpu),s:'across fleet',i:ic.cpu,c:'sky',g:'var(--grad-1)'},
    {l:'Memory',v:fmt(Math.round(ram)),u:'GB',s:'RAM provisioned',i:ic.ram,c:'violet',g:'var(--grad-2)'},
    {l:'Storage',v:fmt(Math.round(storage)),u:'GB',s:'disk allocated',i:ic.disk,c:'amber',g:'var(--grad-3)'},
    {l:'SQL Servers',v:sql,s:state.sql.length+' instances',i:ic.sql,c:'rose',g:'var(--grad-4)'},
    {l:'Protected',v:pct+'%',s:backup+'/'+total+' backed up',i:ic.shield,c:pct>=80?'emerald':pct>=50?'amber':'rose',g:pct>=80?'var(--grad-1)':pct>=50?'var(--grad-3)':'var(--grad-4)'}
  ];
  document.getElementById('kpiGrid').innerHTML = kpis.map(k=>{
    const[bg,fg]=cm[k.c];
    return '<div class="kpi" style="--grad:'+k.g+';--icon-bg:'+bg+';--icon-fg:'+fg+'"><div class="kpi-icon-wrap">'+k.i+'</div><div class="kpi-label">'+k.l+'</div><div class="kpi-value">'+k.v+(k.u?'<span class="kpi-unit">'+k.u+'</span>':'')+'</div><div class="kpi-sub">'+k.s+'</div></div>';
  }).join('');
}

function renderInsights(rows) {
  const stopped=rows.filter(r=>!/running/i.test(r.PowerState)).length;
  const unprotected=rows.filter(r=>!bool(r.BackupEnabled)).length;
  const pending=rows.filter(r=>bool(r.PendingReboot)).length;
  const pip=rows.filter(r=>String(r.PublicIPs||'').trim()).length;
  const cards=[
    {n:stopped,t:'Stopped VMs',d:'Allocated but not running - review for cost',c:stopped>0?'warn':'ok'},
    {n:unprotected,t:'Unprotected VMs',d:'Not configured with Azure Backup',c:unprotected>0?'err':'ok'},
    {n:pending,t:'Pending reboot',d:'Patches awaiting restart',c:pending>0?'warn':'ok'},
    {n:pip,t:'Public IPs exposed',d:'VMs reachable from internet',c:pip>0?'warn':'ok'}
  ];
  document.getElementById('insightsRow').innerHTML=cards.map(c=>'<div class="insight-card '+c.c+'"><div class="insight-num '+c.c+'">'+c.n+'</div><div class="insight-title">'+c.t+'</div><div class="insight-desc">'+c.d+'</div></div>').join('');
}

function destroyChart(id){if(state.charts[id]){state.charts[id].destroy();delete state.charts[id]}}
function tally(rows,key,fn){const m=new Map();rows.forEach(r=>{let k=fn?fn(r):r[key];if(k===''||k==null)k='(none)';m.set(k,(m.get(k)||0)+1)});return[...m.entries()].sort((a,b)=>b[1]-a[1])}

function barChart(id,data,color,horiz){
  destroyChart(id);
  const ctx=document.getElementById(id).getContext('2d');
  const grad=ctx.createLinearGradient(0,0,horiz?400:0,horiz?0:260);
  grad.addColorStop(0,color);grad.addColorStop(1,color+'60');
  state.charts[id]=new Chart(ctx,{type:'bar',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:grad,borderRadius:4,maxBarThickness:22}]},
    options:{indexAxis:horiz?'y':'x',maintainAspectRatio:false,plugins:{legend:{display:false},tooltip:{backgroundColor:'#11141c',borderColor:'#2a3142',borderWidth:1,padding:10,cornerRadius:6}},
      scales:{x:{grid:{color:'#1f2533'},ticks:{font:{size:10}}},y:{grid:{color:'#1f2533'},ticks:{font:{size:10}}}}}});
}
function donutChart(id,data){
  destroyChart(id);
  const ctx=document.getElementById(id).getContext('2d');
  state.charts[id]=new Chart(ctx,{type:'doughnut',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:PALETTE,borderColor:'#11141c',borderWidth:3}]},
    options:{maintainAspectRatio:false,cutout:'68%',plugins:{legend:{position:'right',labels:{boxWidth:10,padding:12,font:{size:12}}},tooltip:{backgroundColor:'#11141c',borderColor:'#2a3142',borderWidth:1,padding:10,cornerRadius:6}}}});
}

function renderCharts(rows) {
  barChart('chartRegion',tally(rows,'Location'),COLORS.emerald);
  barChart('chartSize',tally(rows,'VMSize').slice(0,8),COLORS.sky);
  donutChart('chartOS',tally(rows,'OSType'));
  donutChart('chartPower',tally(rows,'PowerState'));
  donutChart('chartBackup',[['Protected',rows.filter(r=>bool(r.BackupEnabled)).length],['Unprotected',rows.filter(r=>!bool(r.BackupEnabled)).length]]);
  barChart('chartStorage',rows.map(r=>[r.VMName||'(unnamed)',vmStorage(r)]).sort((a,b)=>b[1]-a[1]).slice(0,10),COLORS.amber,true);
}

function pill(t,k){return'<span class="pill pill-'+k+'">'+t+'</span>'}
const vmCols=[
  {k:'VMName',label:'VM Name',primary:true},
  {k:'Hostname',label:'Hostname'},
  {k:'PrivateIPs',label:'Private IP',mono:true},
  {k:'OSType',label:'OS'},
  {k:'VMSize',label:'Size',mono:true},
  {k:'CPUCores',label:'vCPU'},
  {k:'RAM_GB',label:'RAM',render:v=>v?v+' GB':'-'},
  {k:'Location',label:'Region'},
  {k:'PowerState',label:'State',render:v=>/running/i.test(v)?pill('Running','ok'):/deallocated/i.test(v)?pill('Deallocated','neutral'):/stopped/i.test(v)?pill('Stopped','neutral'):pill(v||'?','warn')},
  {k:'SQLInstalled',label:'SQL',render:v=>bool(v)?pill('SQL','info'):'-'},
  {k:'BackupEnabled',label:'Backup',render:v=>bool(v)?pill('On','ok'):pill('Off','err')},
  {k:'PendingReboot',label:'Reboot',render:v=>bool(v)?pill('Pending','warn'):'-'},
  {k:'Subscription',label:'Subscription'}
];

function renderTable() {
  const rows=filtered();
  const term=document.getElementById('searchVm').value.toLowerCase().trim();
  let view=term?rows.filter(r=>Object.values(r).some(v=>String(v).toLowerCase().includes(term))):rows;
  if (state.sort.col) {
    view=[...view].sort((a,b)=>{const av=a[state.sort.col],bv=b[state.sort.col];const an=parseFloat(av),bn=parseFloat(bv);if(!isNaN(an)&&!isNaN(bn))return(an-bn)*state.sort.dir;return String(av).localeCompare(String(bv))*state.sort.dir});
  }
  const head='<thead><tr>'+vmCols.map(c=>'<th data-col="'+c.k+'">'+c.label+(state.sort.col===c.k?'<span class="sort-arrow">'+(state.sort.dir===1?'^':'v')+'</span>':'')+'</th>').join('')+'</tr></thead>';
  const body='<tbody>'+view.map(r=>'<tr>'+vmCols.map(c=>{
    const val=r[c.k]===''||r[c.k]==null?'-':r[c.k];
    const cls=(c.primary?'primary ':'')+(c.mono?'mono':'');
    const inner=c.render?c.render(r[c.k]):(c.mono?'<span class="mono">'+val+'</span>':val);
    return'<td class="'+cls+'">'+inner+'</td>';
  }).join('')+'</tr>').join('')+'</tbody>';
  document.getElementById('vmTable').innerHTML=head+body;
  document.getElementById('badge-vms').textContent=view.length;
  document.querySelectorAll('#vmTable th').forEach(th=>th.addEventListener('click',()=>{
    const c=th.dataset.col;if(state.sort.col===c)state.sort.dir*=-1;else{state.sort.col=c;state.sort.dir=1}renderTable();
  }));
}

function emptyState(t,d){return'<tbody><tr><td colspan="20"><div class="empty-state"><h3>'+t+'</h3><p>'+d+'</p></div></td></tr></tbody>'}

function renderDiskTable() {
  const vmNames=new Set(filtered().map(r=>r.VMName));
  const view=state.disks.filter(d=>vmNames.has(d.VMName));
  if (state.disks.length===0){document.getElementById('diskTable').innerHTML=emptyState('No disk data','No disks were collected during the script run.');document.getElementById('badge-disks').textContent=0;return}
  const cols=['Subscription','VMName','DiskName','Role','SizeGB','SkuType','LUN','Encryption','Caching'];
  document.getElementById('diskTable').innerHTML='<thead><tr>'+cols.map(c=>'<th>'+c+'</th>').join('')+'</tr></thead><tbody>'+view.map(r=>'<tr>'+cols.map(c=>{let v=r[c]===''||r[c]==null?'-':r[c];if(c==='Role')v=pill(v,v==='OS'?'info':'neutral');return'<td>'+v+'</td>'}).join('')+'</tr>').join('')+'</tbody>';
  document.getElementById('badge-disks').textContent=view.length;
}

function renderSqlTable() {
  const vmNames=new Set(filtered().map(r=>r.VMName));
  const sqlRows=state.sql.filter(s=>vmNames.has(s.VMName));
  const sqlVMNames=new Set(sqlRows.map(s=>s.VMName));
  const azureDetected=filtered().filter(v=>bool(v.SQLInstalled)&&!sqlVMNames.has(v.VMName));
  const syn=azureDetected.map(v=>({Subscription:v.Subscription,VMName:v.VMName,Hostname:v.Hostname,Instance:'(detected from image)',Edition:v.OSImage,Version:v.SQLSummary||'',ServiceState:v.PowerState,Databases:''}));
  const combined=[...sqlRows,...syn];
  if (combined.length===0){document.getElementById('sqlTable').innerHTML=emptyState('No SQL instances','No SQL Server detected. Re-run without -SkipRunCommand on running VMs to scan in-guest.');document.getElementById('badge-sql').textContent=0;return}
  const cols=['Subscription','VMName','Hostname','Instance','Edition','Version','ServiceState','Databases'];
  document.getElementById('sqlTable').innerHTML='<thead><tr>'+cols.map(c=>'<th>'+c+'</th>').join('')+'</tr></thead><tbody>'+combined.map(r=>'<tr>'+cols.map(c=>{let v=r[c]===''||r[c]==null?'-':r[c];if(c==='ServiceState')return'<td>'+(/running|active/i.test(v)?pill(v,'ok'):pill(v||'?','neutral'))+'</td>';return'<td>'+v+'</td>'}).join('')+'</tr>').join('')+'</tbody>';
  document.getElementById('badge-sql').textContent=combined.length;
}

function exportFiltered() {
  const rows=filtered();if (rows.length===0){alert('Nothing to export.');return}
  const headers=Object.keys(rows[0]);
  const csv=[headers.join(',')].concat(rows.map(r=>headers.map(h=>{const v=r[h]==null?'':String(r[h]);return/[",\n]/.test(v)?'"'+v.replace(/"/g,'""')+'"':v}).join(','))).join('\n');
  const blob=new Blob([csv],{type:'text/csv;charset=utf-8'});
  const url=URL.createObjectURL(blob);
  const a=document.createElement('a');a.href=url;a.download='vm_inventory_'+Date.now()+'.csv';a.click();
  URL.revokeObjectURL(url);
}

function renderAll(){const rows=filtered();renderKPIs(rows);renderInsights(rows);renderCharts(rows);renderTable();renderDiskTable();renderSqlTable()}
renderAll();
</script>
</body>
</html>
'@

$html = $htmlTemplate.Replace('__DATA__', $dataJson)
$htmlPath = Join-Path $OutputPath 'Dashboard.html'
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($htmlPath, $html, $utf8NoBom)

Write-Host "`n========== DONE ==========" -ForegroundColor Green
Write-Host ""
Write-Host "  DASHBOARD: $htmlPath" -ForegroundColor Cyan -BackgroundColor Black
Write-Host ""
Write-Host "  Raw CSVs (optional):"
Write-Host "    $vmCsv"
Write-Host "    $diskCsv"
Write-Host "    $sqlCsv"
Write-Host ""
Write-Host "  Counts: $($vmInventory.Count) VMs / $($diskInventory.Count) disks / $($sqlInventory.Count) SQL rows"
$sqlAzure = ($sqlInventory | Where-Object DetectedFrom -ne 'InGuest').Count
$sqlInGuest = ($sqlInventory | Where-Object DetectedFrom -eq 'InGuest').Count
Write-Host "    SQL via Azure metadata: $sqlAzure"
Write-Host "    SQL via in-guest scan : $sqlInGuest"
Write-Host ""
Write-Host "  Cloud Shell: click 'Manage files' -> 'Download' -> select Dashboard.html"
Write-Host "  Then double-click it locally. No upload step needed." -ForegroundColor Green
if (Test-Path $errorLog) {
    Write-Host "  Log: $errorLog ($((Get-Content $errorLog | Measure-Object -Line).Lines) entries)" -ForegroundColor Yellow
}
=======
function fmt(n){return n==null||isNaN(n)?'\u2014':Number(n).toLocaleString()}
function fill(id,vals){const s=document.getElementById(id);while(s.options.length>1)s.remove(1);vals.forEach(v=>{const o=document.createElement('option');o.value=v;o.textContent=v;s.appendChild(o)})}
function pill(t,k){return`<span class="pill pill-${k}">${t}</span>`}
function freeBar(pct){const p=num(pct);const color=p<10?'#dc2626':p<20?'#d97706':'#059669';return`<span class="bar-mini"><span class="bar-mini-fill" style="width:${Math.max(0,Math.min(100,p))}%;background:${color}"></span></span><span class="mono">${p}%</span>`}
function filtered(){const f={sub:document.getElementById('fSub').value,env:document.getElementById('fEnv').value,os:document.getElementById('fOS').value,power:document.getElementById('fPower').value,loc:document.getElementById('fLoc').value};return state.vms.filter(v=>(!f.sub||v.Subscription===f.sub)&&(!f.env||getEnv(v.Tags)===f.env)&&(!f.os||v.OSType===f.os)&&(!f.power||v.PowerState===f.power)&&(!f.loc||v.Location===f.loc))}
function renderKPIs(rows){
  const total=rows.length,running=rows.filter(r=>/running/i.test(r.PowerState)).length;
  const cpu=rows.reduce((s,r)=>s+num(r.CPUCores),0);
  const ram=rows.reduce((s,r)=>s+num(r.RAM_GB),0);
  const storage=rows.reduce((s,r)=>s+num(r.TotalStorageGB),0);
  const sql=rows.filter(r=>bool(r.SQLInstalled)).length;
  const runPct=total?Math.round(running/total*100):0;
  const ic={server:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="2" width="20" height="8" rx="2"/><rect x="2" y="14" width="20" height="8" rx="2"/><line x1="6" y1="6" x2="6.01" y2="6"/><line x1="6" y1="18" x2="6.01" y2="18"/></svg>',cpu:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="4" y="4" width="16" height="16" rx="2"/><rect x="9" y="9" width="6" height="6"/></svg>',ram:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M6 19V5h12v14"/></svg>',disk:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/></svg>',sql:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M21 12c0 1.66-4 3-9 3s-9-1.34-9-3"/></svg>',pulse:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M22 12h-4l-3 9L9 3l-3 9H2"/></svg>'};
  const kpis=[
    {label:'Total VMs',value:total,sub:`${running} running`,icon:ic.server,bg:'rgba(79,70,229,.1)',fg:'#4f46e5',accent:'#4f46e5'},
    {label:'vCPU cores',value:fmt(cpu),sub:'across fleet',icon:ic.cpu,bg:'rgba(8,145,178,.1)',fg:'#0891b2',accent:'#0891b2'},
    {label:'Memory',value:fmt(Math.round(ram)),unit:'GB',sub:'RAM provisioned',icon:ic.ram,bg:'rgba(5,150,105,.1)',fg:'#059669',accent:'#059669'},
    {label:'Storage',value:fmt(Math.round(storage)),unit:'GB',sub:'disk allocated',icon:ic.disk,bg:'rgba(217,119,6,.1)',fg:'#d97706',accent:'#d97706'},
    {label:'SQL servers',value:sql,sub:`${state.sql.length} services`,icon:ic.sql,bg:'rgba(220,38,38,.1)',fg:'#dc2626',accent:'#dc2626'},
    {label:'Availability',value:`${runPct}%`,sub:`${running} of ${total} active`,icon:ic.pulse,bg:'rgba(124,58,237,.1)',fg:'#7c3aed',accent:'#7c3aed'}
  ];
  document.getElementById('kpiGrid').innerHTML=kpis.map(k=>`<div class="kpi" style="--accent:${k.accent};--icon-bg:${k.bg};--icon-fg:${k.fg}"><div class="kpi-icon-wrap">${k.icon}</div><div class="kpi-label">${k.label}</div><div class="kpi-value">${k.value}${k.unit?`<span class="kpi-unit">${k.unit}</span>`:''}</div><div class="kpi-sub">${k.sub}</div></div>`).join('');
}
function renderInsights(rows){
  const stopped=rows.filter(r=>!/running/i.test(r.PowerState)).length;
  const vmSet=new Set(rows.map(r=>r.VMName));
  const lowDisk=state.drives.filter(d=>vmSet.has(d.VMName)&&num(d.FreePercent)<10).length;
  const sqlManual=state.sql.filter(s=>vmSet.has(s.VMName)&&/^(manual|disabled)$/i.test(s.StartMode)).length;
  const sqlStopped=state.sql.filter(s=>vmSet.has(s.VMName)&&!/running|active/i.test(s.ServiceStatus)).length;
  const c=[
    {n:stopped,t:'Stopped VMs',d:'Powered off or deallocated',cls:stopped>0?'warn':'ok'},
    {n:lowDisk,t:'Low disk space',d:'Drives below 10% free',cls:lowDisk>0?'err':'ok'},
    {n:sqlStopped,t:'SQL services stopped',d:'Services not currently running',cls:sqlStopped>0?'warn':'ok'},
    {n:sqlManual,t:'Manual / disabled services',d:'SQL services not set to Automatic',cls:sqlManual>0?'warn':'ok'}
  ];
  document.getElementById('insightsRow').innerHTML=c.map(x=>`<div class="insight-card ${x.cls}"><div class="insight-num ${x.cls}">${x.n}</div><div class="insight-title">${x.t}</div><div class="insight-desc">${x.d}</div></div>`).join('');
}
function destroyChart(id){if(state.charts[id]){state.charts[id].destroy();delete state.charts[id]}}
function tally(rows,key,fn){const m=new Map();rows.forEach(r=>{let k=fn?fn(r):r[key];if(k===''||k==null)k='(none)';m.set(k,(m.get(k)||0)+1)});return[...m.entries()].sort((a,b)=>b[1]-a[1])}
function barChart(id,data,color,h){destroyChart(id);const ctx=document.getElementById(id).getContext('2d');state.charts[id]=new Chart(ctx,{type:'bar',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:color,borderRadius:4,maxBarThickness:22}]},options:{indexAxis:h?'y':'x',maintainAspectRatio:false,plugins:{legend:{display:false},tooltip:{backgroundColor:'#fff',titleColor:'#0f172a',bodyColor:'#475569',borderColor:'#e2e8f0',borderWidth:1,padding:10,cornerRadius:8,boxPadding:6}},scales:{x:{grid:{color:'#f1f5f9',drawBorder:false}},y:{grid:{color:'#f1f5f9',drawBorder:false}}}}})}
function donutChart(id,data){destroyChart(id);const ctx=document.getElementById(id).getContext('2d');state.charts[id]=new Chart(ctx,{type:'doughnut',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:COLORS,borderColor:'#fff',borderWidth:3}]},options:{maintainAspectRatio:false,cutout:'68%',plugins:{legend:{position:'right',labels:{boxWidth:10,padding:12,font:{size:12}}},tooltip:{backgroundColor:'#fff',titleColor:'#0f172a',bodyColor:'#475569',borderColor:'#e2e8f0',borderWidth:1,padding:10,cornerRadius:8}}}})}
function renderCharts(rows){
  barChart('chartRegion',tally(rows,'Location'),'#4f46e5');
  barChart('chartSize',tally(rows,'VMSize').slice(0,8),'#0891b2');
  donutChart('chartOS',tally(rows,'OSType'));
  donutChart('chartPower',tally(rows,'PowerState'));
  donutChart('chartDiskType',tally(rows,'OSDiskType'));
  barChart('chartStorage',rows.map(r=>[r.VMName||'(unnamed)',num(r.TotalStorageGB)]).sort((a,b)=>b[1]-a[1]).slice(0,10),'#d97706',true);
}
const vmCols=[
  {k:'VMName',label:'VM name',primary:true},
  {k:'Hostname',label:'Hostname'},
  {k:'PrivateIP',label:'Private IP',mono:true},
  {k:'OSType',label:'OS'},
  {k:'OSEdition',label:'OS edition'},
  {k:'VMSize',label:'Size',mono:true},
  {k:'CPUCores',label:'vCPU'},
  {k:'RAM_GB',label:'RAM',render:v=>v?`${v} GB`:'\u2014'},
  {k:'DiskCount',label:'Disks'},
  {k:'TotalStorageGB',label:'Storage',render:v=>v?`${v} GB`:'\u2014'},
  {k:'OSDiskType',label:'Disk type',mono:true},
  {k:'PowerState',label:'State',render:v=>/running/i.test(v)?pill('Running','ok'):/deallocated/i.test(v)?pill('Deallocated','neutral'):pill(v||'?','warn')},
  {k:'SQLInstalled',label:'SQL',render:v=>bool(v)?pill('SQL','info'):'\u2014'},
  {k:'LastBootTime',label:'Last boot',mono:true},
  {k:'Subscription',label:'Subscription'}
];
const driveCols=[
  {k:'VMName',label:'VM name',primary:true},
  {k:'Hostname',label:'Hostname'},
  {k:'Drive',label:'Drive',mono:true},
  {k:'FileSystem',label:'FS',mono:true},
  {k:'TotalGB',label:'Total',render:v=>v?`${v} GB`:'\u2014'},
  {k:'UsedGB',label:'Used',render:v=>v?`${v} GB`:'\u2014'},
  {k:'FreeGB',label:'Free',render:v=>v?`${v} GB`:'\u2014'},
  {k:'FreePercent',label:'Free %',render:v=>freeBar(v)},
  {k:'Subscription',label:'Subscription'}
];
const sqlCols=[
  {k:'VMName',label:'VM',primary:true},
  {k:'Instance',label:'Instance',mono:true},
  {k:'Edition',label:'Edition'},
  {k:'Version',label:'Version',mono:true},
  {k:'ProductLevel',label:'Level',mono:true},
  {k:'MaxMemoryMB',label:'Max memory',render:v=>v?`${fmt(v)} MB`:'\u2014'},
  {k:'ServiceName',label:'Service',mono:true},
  {k:'ServiceStatus',label:'Status',render:v=>/running|active/i.test(v)?pill('Running','ok'):/stopped/i.test(v)?pill('Stopped','err'):pill(v||'?','warn')},
  {k:'StartMode',label:'Start mode',render:v=>/automatic/i.test(v)?pill('Auto','ok'):/manual/i.test(v)?pill('Manual','warn'):/disabled/i.test(v)?pill('Disabled','err'):pill(v||'?','neutral')},
  {k:'ServiceStartTime',label:'Service started',mono:true}
];
function renderGenericTable(tableId,badgeId,searchId,cols,data){
  const term=document.getElementById(searchId).value.toLowerCase().trim();
  let view=term?data.filter(r=>Object.values(r).some(v=>String(v).toLowerCase().includes(term))):data;
  if(state.sort.tableId===tableId&&state.sort.col){
    view=[...view].sort((a,b)=>{const av=a[state.sort.col],bv=b[state.sort.col];const an=parseFloat(av),bn=parseFloat(bv);if(!isNaN(an)&&!isNaN(bn))return(an-bn)*state.sort.dir;return String(av).localeCompare(String(bv))*state.sort.dir});
  }
  const head='<thead><tr>'+cols.map(c=>`<th data-col="${c.k}">${c.label}</th>`).join('')+'</tr></thead>';
  const body='<tbody>'+view.map(r=>'<tr>'+cols.map(c=>{const val=r[c.k]===''||r[c.k]==null?'\u2014':r[c.k];const cls=(c.primary?'primary ':'')+(c.mono?'mono':'');const inner=c.render?c.render(r[c.k]):(c.mono?`<span class="mono">${val}</span>`:val);return`<td class="${cls}">${inner}</td>`}).join('')+'</tr>').join('')+'</tbody>';
  document.getElementById(tableId).innerHTML=head+body;document.getElementById(badgeId).textContent=view.length;
  document.querySelectorAll(`#${tableId} th`).forEach(th=>th.addEventListener('click',()=>{const c=th.dataset.col;if(state.sort.col===c&&state.sort.tableId===tableId)state.sort.dir*=-1;else{state.sort.col=c;state.sort.dir=1;state.sort.tableId=tableId}renderAll()}));
}
function emptyTable(t,d){return`<tbody><tr><td><div class="empty-state"><h3>${t}</h3><p>${d}</p></div></td></tr></tbody>`}
function renderVmTable(){renderGenericTable('vmTable','badge-vms','searchVm',vmCols,filtered())}
function renderDriveTable(){const vmNames=new Set(filtered().map(r=>r.VMName));const view=state.drives.filter(d=>vmNames.has(d.VMName));if(state.drives.length===0){document.getElementById('driveTable').innerHTML=emptyTable('No drive data','Drive data requires Run Command to execute on running VMs. None ran for this snapshot.');document.getElementById('badge-drives').textContent=0;return}renderGenericTable('driveTable','badge-drives','searchDrive',driveCols,view)}
function renderSqlTable(){const vmNames=new Set(filtered().map(r=>r.VMName));const view=state.sql.filter(s=>vmNames.has(s.VMName));if(state.sql.length===0){document.getElementById('sqlTable').innerHTML=emptyTable('No SQL data','No SQL Server services detected on any scanned VM.');document.getElementById('badge-sql').textContent=0;return}renderGenericTable('sqlTable','badge-sql','searchSql',sqlCols,view)}
function exportFiltered(){const rows=filtered();if(rows.length===0){alert('Nothing to export.');return}const h=Object.keys(rows[0]);const csv=[h.join(',')].concat(rows.map(r=>h.map(k=>{const v=r[k]==null?'':String(r[k]);return /[",\n]/.test(v)?`"${v.replace(/"/g,'""')}"`:v}).join(','))).join('\n');const b=new Blob([csv],{type:'text/csv;charset=utf-8'});const u=URL.createObjectURL(b);const a=document.createElement('a');a.href=u;a.download=`vm_inventory_${Date.now()}.csv`;a.click();URL.revokeObjectURL(u)}
function renderAll(){const r=filtered();renderKPIs(r);renderInsights(r);renderCharts(r);renderVmTable();renderDriveTable();renderSqlTable()}
document.addEventListener('DOMContentLoaded',()=>{
  fill('fSub',uniq(state.vms.map(v=>v.Subscription)));
  fill('fEnv',uniq(state.vms.map(v=>getEnv(v.Tags))));
  fill('fOS',uniq(state.vms.map(v=>v.OSType)));
  fill('fPower',uniq(state.vms.map(v=>v.PowerState)));
  fill('fLoc',uniq(state.vms.map(v=>v.Location)));
  ['fSub','fEnv','fOS','fPower','fLoc'].forEach(id=>document.getElementById(id).addEventListener('change',renderAll));
  document.getElementById('clearFilters').addEventListener('click',()=>{['fSub','fEnv','fOS','fPower','fLoc'].forEach(id=>document.getElementById(id).value='');['searchVm','searchDrive','searchSql'].forEach(id=>document.getElementById(id).value='');state.sort={col:null,dir:1};renderAll()});
  ['searchVm','searchDrive','searchSql'].forEach(id=>document.getElementById(id).addEventListener('input',renderAll));
  document.getElementById('exportCsv').addEventListener('click',exportFiltered);
  document.querySelectorAll('.tab').forEach(t=>t.addEventListener('click',()=>{document.querySelectorAll('.tab').forEach(x=>x.classList.remove('active'));t.classList.add('active');['vms','drives','sql'].forEach(n=>document.getElementById('tab-'+n).style.display=n===t.dataset.tab?'block':'none')}));
  renderAll();
});
</script></body></html>
'@

$dashboardHtml = $htmlTemplate.Replace('__VMS__',$vmJson).Replace('__DRIVES__',$driveJson).Replace('__SQL__',$sqlJson).Replace('__GENERATED__',$genAt).Replace('__VM_COUNT__',"$($vmInventory.Count)").Replace('__SUB_LIST__',$subList)
$dashboardPath = Join-Path $OutputPath 'Dashboard.html'
[System.IO.File]::WriteAllText($dashboardPath, $dashboardHtml, [System.Text.UTF8Encoding]::new($false))

Write-Host "`n========== DONE ==========" -ForegroundColor Green
Write-Host "VMs:       $($vmInventory.Count)    -> $vmCsv"
Write-Host "Drives:    $($driveInventory.Count) -> $driveCsv"
Write-Host "SQL svcs:  $($sqlInventory.Count)   -> $sqlCsv"
Write-Host "Dashboard:                          -> $dashboardPath" -ForegroundColor Cyan
if (Test-Path $errorLog) { Write-Host "`nLog: $errorLog" -ForegroundColor Yellow }
Write-Host "`n>> Download Dashboard.html via Manage files in Cloud Shell <<" -ForegroundColor Green
>>>>>>> Stashed changes
