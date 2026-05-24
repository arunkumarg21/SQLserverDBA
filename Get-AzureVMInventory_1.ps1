<#
.SYNOPSIS  Azure VM Inventory v4 — multi-path SQL detection.
.DESCRIPTION
  SQL is detected via FIVE paths (any one hits = flagged as SQL):
    1) Registry  : HKLM:\...\Microsoft SQL Server\Instance Names\SQL (+ WOW6432)
    2) Services  : MSSQL*, SQLSERVERAGENT, SQLBrowser, MSSQLFDLauncher*, ReportServer*, MSOLAP*
    3) Processes : sqlservr.exe, sqlagent.exe, sqlbrowser.exe
    4) TCP port  : 1433 listening
    5) Files     : sqlservr.exe under Program Files*\Microsoft SQL Server
  Linux: mssql-server systemd unit, sqlservr process, port 1433, /opt/mssql/bin/sqlservr.
  PLUS the Azure-level detection (image + SqlVirtualMachine provider).
  At the end, generates a self-contained Dashboard.html with all data embedded.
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

Write-Host "==> Output: $OutputPath" -ForegroundColor Cyan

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
$targetVMs = @(); $targetSubs = @()
if ($VMListFile)       { $targetVMs  += Read-ListFile -Path $VMListFile }
if ($VMName)           { $targetVMs  += $VMName }
if ($SubscriptionFile) { $targetSubs += Read-ListFile -Path $SubscriptionFile }
if ($SubscriptionId)   { $targetSubs += $SubscriptionId }
$targetVMs  = @($targetVMs  | Select-Object -Unique)
$targetSubs = @($targetSubs | Select-Object -Unique)

if ($targetVMs.Count)  { Write-Host "==> Filtering to $($targetVMs.Count) VM(s)" -ForegroundColor Cyan }
if ($targetSubs.Count) { Write-Host "==> Filtering to $($targetSubs.Count) sub(s)" -ForegroundColor Cyan }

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

$vmInventory   = New-Object System.Collections.Generic.List[object]
$diskInventory = New-Object System.Collections.Generic.List[object]
$sqlInventory  = New-Object System.Collections.Generic.List[object]
$notFound      = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($n in $targetVMs) { [void]$notFound.Add($n) }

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

# ---------- Windows in-guest script with multi-path SQL detection ----------
$winScript = @'
$ErrorActionPreference = 'SilentlyContinue'
$out = [ordered]@{}
$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$out.Hostname     = $env:COMPUTERNAME
$out.FQDN         = "$($cs.DNSHostName).$($cs.Domain)"
$out.DomainJoined = $cs.PartOfDomain
$out.Domain       = $cs.Domain
$out.OSName       = $os.Caption
$out.OSBuild      = $os.BuildNumber
$out.LastBootTime = $os.LastBootUpTime
$drives = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
    "{0}|{1}|{2:N1}GB|{3:N1}GB|{4:N1}%" -f $_.DeviceID,$_.FileSystem,($_.Size/1GB),($_.FreeSpace/1GB),(($_.Size-$_.FreeSpace)/$_.Size*100)
}
$out.Drives = ($drives -join '; ')
$pending = $false
if (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending' -EA SilentlyContinue) {$pending=$true}
if (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired' -EA SilentlyContinue) {$pending=$true}
$out.PendingReboot = $pending

# ========== MULTI-PATH SQL DETECTION ==========
$sqlEvidence = @()
$sqlInstances = @()

# Path 1: Registry (64-bit)
foreach ($regPath in @(
    'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server\Instance Names\SQL'
)) {
    $reg = Get-ItemProperty $regPath -EA SilentlyContinue
    if ($reg) {
        foreach ($prop in $reg.PSObject.Properties) {
            if ($prop.Name -in 'PSPath','PSParentPath','PSChildName','PSDrive','PSProvider') { continue }
            $sqlInstances += [PSCustomObject]@{ Name=$prop.Name; Id=$prop.Value; Source='Registry' }
            $sqlEvidence += "registry:$($prop.Name)"
        }
    }
}

# Path 2: Services (MSSQL*, SQLSERVERAGENT, SQLBrowser, etc.)
$sqlServices = Get-Service -EA SilentlyContinue | Where-Object {
    $_.Name -match '^MSSQL' -or
    $_.Name -eq 'SQLSERVERAGENT' -or
    $_.Name -match '^SQLAgent\$' -or
    $_.Name -eq 'SQLBrowser' -or
    $_.Name -eq 'SQLWriter' -or
    $_.Name -match '^MSSQLFDLauncher' -or
    $_.Name -match '^ReportServer' -or
    $_.Name -match '^MSOLAP' -or
    $_.Name -eq 'SSASTELEMETRY' -or
    $_.Name -match '^MSSQLServerOLAPService'
}
foreach ($svc in $sqlServices) {
    $sqlEvidence += "service:$($svc.Name)($($svc.Status))"
    if ($svc.Name -match '^MSSQL\$(.+)$') {
        $instName = $Matches[1]
        if (-not ($sqlInstances | Where-Object Name -eq $instName)) {
            $sqlInstances += [PSCustomObject]@{ Name=$instName; Id=''; Source='Service' }
        }
    } elseif ($svc.Name -eq 'MSSQLSERVER') {
        if (-not ($sqlInstances | Where-Object Name -eq 'MSSQLSERVER')) {
            $sqlInstances += [PSCustomObject]@{ Name='MSSQLSERVER'; Id=''; Source='Service' }
        }
    }
}

# Path 3: Processes
$sqlProcs = Get-Process -EA SilentlyContinue | Where-Object { $_.Name -in 'sqlservr','sqlagent','sqlbrowser','sqlwriter','reportingservicesservice','msmdsrv' }
foreach ($p in $sqlProcs) { $sqlEvidence += "process:$($p.Name)" }

# Path 4: Listening on TCP 1433
try {
    $listening = Get-NetTCPConnection -State Listen -EA SilentlyContinue | Where-Object { $_.LocalPort -in 1433,1434 }
    foreach ($l in $listening) { $sqlEvidence += "tcp:$($l.LocalPort)" }
} catch {}

# Path 5: Binary file on disk
$sqlBinaries = @()
foreach ($searchPath in @('C:\Program Files\Microsoft SQL Server','C:\Program Files (x86)\Microsoft SQL Server')) {
    if (Test-Path $searchPath) {
        $found = Get-ChildItem -Path $searchPath -Filter 'sqlservr.exe' -Recurse -EA SilentlyContinue -ErrorAction SilentlyContinue | Select-Object -First 5
        foreach ($f in $found) {
            $sqlBinaries += $f.FullName
            $sqlEvidence += "binary:$($f.FullName)"
        }
    }
}

# Now enrich each detected instance with version/edition where possible
$sqlData = @()
foreach ($inst in ($sqlInstances | Sort-Object Name -Unique)) {
    $setup = $null
    if ($inst.Id) {
        $setup = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$($inst.Id)\Setup" -EA SilentlyContinue
        if (-not $setup) {
            $setup = Get-ItemProperty "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server\$($inst.Id)\Setup" -EA SilentlyContinue
        }
    }
    $svcName = if ($inst.Name -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { "MSSQL`$$($inst.Name)" }
    $svc = Get-Service -Name $svcName -EA SilentlyContinue

    # Try to query the instance for databases
    $dbs = ''
    if ($svc -and $svc.Status -eq 'Running') {
        try {
            $serverName = if ($inst.Name -eq 'MSSQLSERVER') {$env:COMPUTERNAME} else {"$env:COMPUTERNAME\$($inst.Name)"}
            $conn = New-Object System.Data.SqlClient.SqlConnection "Server=$serverName;Integrated Security=True;Connection Timeout=8"
            $conn.Open()
            $cmd = $conn.CreateCommand(); $cmd.CommandText = "SELECT name,recovery_model_desc FROM sys.databases"
            $rdr = $cmd.ExecuteReader(); $list = @()
            while ($rdr.Read()) { $list += "$($rdr['name'])($($rdr['recovery_model_desc']))" }
            $dbs = $list -join ','; $conn.Close()
        } catch { $dbs = "ConnErr:$($_.Exception.Message)" }
    }

    $sqlData += [PSCustomObject]@{
        Instance     = $inst.Name
        Edition      = if ($setup) { $setup.Edition } else { '' }
        Version      = if ($setup) { $setup.Version } else { '' }
        PatchLevel   = if ($setup) { $setup.PatchLevel } else { '' }
        ServiceState = if ($svc) { "$($svc.Status)" } else { 'NotInstalledAsService' }
        StartMode    = if ($svc) { "$($svc.StartType)" } else { '' }
        Databases    = $dbs
        DetectedVia  = $inst.Source
    }
}

# Even with no enumerated instance, evidence alone counts
if ($sqlData.Count -eq 0 -and $sqlEvidence.Count -gt 0) {
    $sqlData += [PSCustomObject]@{
        Instance = 'UnknownInstance'
        Edition = ''; Version = ''; PatchLevel = ''
        ServiceState = ''; StartMode = ''; Databases = ''
        DetectedVia = 'Evidence-only'
    }
}

$out.SQL = ($sqlData | ConvertTo-Json -Compress -Depth 3)
$out.SQLEvidence = ($sqlEvidence | Sort-Object -Unique) -join '; '
$out | ConvertTo-Json -Compress -Depth 4
'@

# ---------- Linux in-guest script with multi-path SQL detection ----------
$linScript = @'
echo "---HOSTNAME---"; hostname -f 2>/dev/null || hostname
echo "---OS---"; cat /etc/os-release 2>/dev/null | grep "PRETTY_NAME="
echo "---UPTIME---"; uptime -s 2>/dev/null
echo "---DRIVES---"; df -hPT --output=source,fstype,size,used,avail,pcent,target | grep -vE "tmpfs|udev|overlay|squashfs"
echo "---SQL---"
SQL_EVIDENCE=""
# Service
if systemctl is-active mssql-server >/dev/null 2>&1; then SQL_EVIDENCE="$SQL_EVIDENCE service:mssql-server;"; fi
# Process
if pgrep -x sqlservr >/dev/null 2>&1; then SQL_EVIDENCE="$SQL_EVIDENCE process:sqlservr;"; fi
# Port 1433
if ss -tlnp 2>/dev/null | grep -q ':1433 '; then SQL_EVIDENCE="$SQL_EVIDENCE tcp:1433;"; fi
# Binary
if [ -f /opt/mssql/bin/sqlservr ]; then SQL_EVIDENCE="$SQL_EVIDENCE binary:/opt/mssql/bin/sqlservr;"; fi
# Package
if command -v rpm >/dev/null 2>&1 && rpm -q mssql-server >/dev/null 2>&1; then SQL_EVIDENCE="$SQL_EVIDENCE pkg:rpm-mssql-server;"; fi
if command -v dpkg >/dev/null 2>&1 && dpkg -l mssql-server 2>/dev/null | grep -q '^ii'; then SQL_EVIDENCE="$SQL_EVIDENCE pkg:dpkg-mssql-server;"; fi
if [ -z "$SQL_EVIDENCE" ]; then echo "no_mssql"; else echo "$SQL_EVIDENCE"; fi
# Version
if [ -f /opt/mssql/bin/sqlservr ]; then /opt/mssql/bin/sqlservr --version 2>/dev/null | head -1; fi
echo "---PENDINGREBOOT---"
if [ -f /var/run/reboot-required ]; then echo "YES"; else echo "NO"; fi
'@

function Test-SqlFromImage { param($vm)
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
    catch { Log-Err "Switch failed $($sub.Name): $($_.Exception.Message)"; continue }

    $sqlVmResources = @{}
    try {
        $sqlRes = Get-AzResource -ResourceType 'Microsoft.SqlVirtualMachine/sqlVirtualMachines' -EA SilentlyContinue
        foreach ($r in $sqlRes) { $sqlVmResources[$r.Name.ToLower()] = $r }
        if ($sqlRes) { Log-Info "Found $($sqlRes.Count) SqlVM provider records in $($sub.Name)" }
    } catch { Log-Err "SqlVM enum: $($_.Exception.Message)" }

    $allVMs = @()
    try { $allVMs = Get-AzVM -Status -EA Stop }
    catch { Log-Err "Get-AzVM failed: $($_.Exception.Message)"; continue }

    if ($targetVMs.Count) { $vms = $allVMs | Where-Object { $targetVMs -contains $_.Name } } else { $vms = $allVMs }
    Write-Host "    $($vms.Count) matching (of $($allVMs.Count) total)"
    foreach ($v in $vms) { [void]$notFound.Remove($v.Name) }
    if ($vms.Count -eq 0) { continue }

    $backupItems = @{}
    try {
        $vaults = Get-AzRecoveryServicesVault -EA SilentlyContinue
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

    $i = 0
    foreach ($vm in $vms) {
        $i++
        Write-Host ("  [{0}/{1}] {2}" -f $i,$vms.Count,$vm.Name) -ForegroundColor White

        $sizeInfo = Get-SizeInfo -Location $vm.Location -SkuName $vm.HardwareProfile.VmSize

        $privIPs=@(); $pubIPs=@(); $nsgs=@(); $subnets=@(); $vnets=@()
        try {
            foreach ($nicId in @($vm.NetworkProfile.NetworkInterfaces.Id)) {
                try {
                    $nic = Get-AzNetworkInterface -ResourceId $nicId -EA Stop
                    foreach ($ipc in $nic.IpConfigurations) {
                        if ($ipc.PrivateIpAddress) { $privIPs += $ipc.PrivateIpAddress }
                        if ($ipc.PublicIpAddress) {
                            try { $pip = Get-AzPublicIpAddress -ResourceId $ipc.PublicIpAddress.Id -EA Stop
                                  if ($pip.IpAddress) { $pubIPs += $pip.IpAddress } } catch {}
                        }
                        if ($ipc.Subnet) {
                            $p = $ipc.Subnet.Id -split '/'
                            if ($p.Length -ge 3) { $vnets += $p[-3]; $subnets += $p[-1] }
                        }
                    }
                    if ($nic.NetworkSecurityGroup) { $nsgs += ($nic.NetworkSecurityGroup.Id -split '/')[-1] }
                } catch { Log-Err "  NIC $($vm.Name): $($_.Exception.Message)" }
            }
        } catch {}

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
                $dSku = Get-Prop $d 'Sku.Name'; $dEnc = Get-Prop $d 'Encryption.Type'
            } catch {}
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

        # ---- Azure-level SQL detection (image + provider) ----
        $sqlFromImage = Test-SqlFromImage -vm $vm
        $sqlFromProvider = $sqlVmResources.ContainsKey($vm.Name.ToLower())
        $sqlAzureFlag = $sqlFromImage -or $sqlFromProvider
        $sqlSource = @()
        if ($sqlFromProvider) { $sqlSource += 'SqlVMProvider' }
        if ($sqlFromImage)    { $sqlSource += 'MarketplaceImage' }

        if ($sqlAzureFlag) {
            $sqlImg = "$(Get-Prop $vm 'StorageProfile.ImageReference.Offer')/$(Get-Prop $vm 'StorageProfile.ImageReference.Sku')"
            $sqlInventory.Add([PSCustomObject]@{
                Subscription=$sub.Name; VMName=$vm.Name; Hostname=''
                Instance='(Azure detected)'; Edition=$sqlImg; Version=''; PatchLevel=''
                ServiceState=$powerState; StartMode=''; Databases=''
                DetectedFrom=($sqlSource -join ',')
            })
            Log-Info "SQL Azure-detected on $($vm.Name) via $($sqlSource -join ',')"
        }

        # ---- In-guest collection ----
        $hostname=''; $osFull=''; $drives=''; $lastBoot=''; $pendingReboot=''; $domain=''
        $sqlSummary=''; $sqlEvidence=''
        if (-not $SkipRunCommand -and $powerState -eq 'VM running') {
            try {
                if ($vm.StorageProfile.OsDisk.OsType -eq 'Windows') {
                    $rc = Invoke-AzVMRunCommand -ResourceGroupName $vm.ResourceGroupName -VMName $vm.Name `
                          -CommandId 'RunPowerShellScript' -ScriptString $winScript -EA Stop
                    $stdout = ($rc.Value | Where-Object Code -like 'ComponentStatus/StdOut/*').Message
                    if ($stdout) {
                        try {
                            $json = $stdout | ConvertFrom-Json -EA Stop
                            $hostname = $json.FQDN
                            $osFull = "$($json.OSName) (Build $($json.OSBuild))"
                            $drives = $json.Drives
                            $lastBoot = $json.LastBootTime
                            $pendingReboot = $json.PendingReboot
                            $domain = if ($json.DomainJoined) { $json.Domain } else { 'WORKGROUP' }
                            $sqlEvidence = $json.SQLEvidence
                            if ($sqlEvidence) {
                                Log-Info "SQL evidence on $($vm.Name): $sqlEvidence"
                            }
                            if ($json.SQL -and $json.SQL -ne 'null' -and $json.SQL -ne '[]') {
                                $sqlDetail = $json.SQL | ConvertFrom-Json -EA SilentlyContinue
                                if ($sqlDetail) {
                                    if ($sqlDetail -isnot [array]) { $sqlDetail = @($sqlDetail) }
                                    $sqlSummary = ($sqlDetail | ForEach-Object { "$($_.Instance)/$($_.Edition)/$($_.DetectedVia)" }) -join '; '
                                    foreach ($s in $sqlDetail) {
                                        $sqlInventory.Add([PSCustomObject]@{
                                            Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                            Instance=$s.Instance; Edition=$s.Edition; Version=$s.Version
                                            PatchLevel=$s.PatchLevel; ServiceState=$s.ServiceState
                                            StartMode=$s.StartMode; Databases=$s.Databases
                                            DetectedFrom="InGuest-$($s.DetectedVia)"
                                        })
                                    }
                                    Log-Info "SQL in-guest on $($vm.Name): $sqlSummary"
                                }
                            }
                        } catch { Log-Err "  Parse JSON $($vm.Name): $($_.Exception.Message)" }
                    }
                } else {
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
                        $osFull = (($sections['OS'] | Where-Object {$_ -match 'PRETTY_NAME'}) -replace 'PRETTY_NAME=','').Trim('"',' ')
                        $drives = ($sections['DRIVES'] -join ' | ').Trim()
                        $lastBoot = ($sections['UPTIME'] -join '').Trim()
                        $pendingReboot = ($sections['PENDINGREBOOT'] -join '').Trim()
                        $sqlText = ($sections['SQL'] -join ' ').Trim()
                        if ($sqlText -and $sqlText -notmatch 'no_mssql') {
                            $sqlSummary = $sqlText
                            $sqlEvidence = $sqlText
                            Log-Info "SQL Linux evidence on $($vm.Name): $sqlText"
                            $sqlInventory.Add([PSCustomObject]@{
                                Subscription=$sub.Name; VMName=$vm.Name; Hostname=$hostname
                                Instance='MSSQL-Linux'; Edition=''; Version=$sqlText
                                PatchLevel=''; ServiceState='active'; StartMode=''
                                Databases=''; DetectedFrom='InGuest-Linux'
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

        $availSet = ''
        if ($vm.AvailabilitySetReference) { $availSet = ($vm.AvailabilitySetReference.Id -split '/')[-1] }
        $sqlInstalledFlag = if ($sqlSummary -or $sqlAzureFlag -or $sqlEvidence) { 'Yes' } else { 'No' }
        $sqlSummaryFinal = if ($sqlSummary) { $sqlSummary } elseif ($sqlAzureFlag) { "(Azure: $($sqlSource -join ','))" } else { '' }

        $vmInventory.Add([PSCustomObject]@{
            Subscription=$sub.Name; SubscriptionId=$sub.Id; ResourceGroup=$vm.ResourceGroupName
            VMName=$vm.Name; Hostname=$hostname; Location=$vm.Location
            Zone=($vm.Zones -join ','); AvailabilitySet=$availSet
            VMSize=$vm.HardwareProfile.VmSize; CPUCores=$sizeInfo.Cores; RAM_GB=$sizeInfo.MemGB
            OSType=$vm.StorageProfile.OsDisk.OsType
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
            DiskEncryption=$osDiskEnc
            BackupEnabled=if ($bkp){'Yes'}else{'No'}
            BackupPolicy=(Get-Prop $bkp 'ProtectionPolicyName')
            LastBackupStatus=(Get-Prop $bkp 'LastBackupStatus')
            LastBackupTime=(Get-Prop $bkp 'LastBackupTime')
            SQLInstalled=$sqlInstalledFlag; SQLSummary=$sqlSummaryFinal
            SQLEvidence=$sqlEvidence
            Tags=$tagsFlat; CreatedTime=$vm.TimeCreated
        })
    }
}

# ---------- Export CSVs ----------
$vmCsv = Join-Path $OutputPath 'VMs.csv'
$diskCsv = Join-Path $OutputPath 'Disks.csv'
$sqlCsv = Join-Path $OutputPath 'SQL.csv'
$vmInventory   | Export-Csv -Path $vmCsv   -NoTypeInformation -Encoding UTF8
$diskInventory | Export-Csv -Path $diskCsv -NoTypeInformation -Encoding UTF8
$sqlInventory  | Export-Csv -Path $sqlCsv  -NoTypeInformation -Encoding UTF8

if ($targetVMs.Count -and $notFound.Count) {
    @($notFound) | Sort-Object | Set-Content -Path (Join-Path $OutputPath 'NotFound.txt') -Encoding UTF8
}

# ---------- Build Dashboard.html ----------
Write-Host "`n==> Generating Dashboard.html ..." -ForegroundColor Cyan
function To-JsonArray($list) {
    if ($null -eq $list -or $list.Count -eq 0) { return '[]' }
    $j = $list | ConvertTo-Json -Depth 5 -Compress
    if ($j -notlike '[*') { $j = "[$j]" }
    return $j.Replace('</','<\/')
}
$vmJson = To-JsonArray $vmInventory
$diskJson = To-JsonArray $diskInventory
$sqlJson = To-JsonArray $sqlInventory
$genAt = (Get-Date).ToString('yyyy-MM-dd HH:mm')
$subList = ($subs | ForEach-Object { $_.Name }) -join ', '

$htmlTemplate = @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8"/><meta name="viewport" content="width=device-width,initial-scale=1.0"/>
<title>Azure VM Inventory Dashboard</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@300;400;500;600;700;800&family=JetBrains+Mono:wght@400;500;600&display=swap" rel="stylesheet">
<script src="https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js"></script>
<style>
:root{--bg:#08090d;--bg-2:#0d0f15;--card:#11141c;--card-2:#161a23;--card-hover:#1c2230;--border:#1f2533;--border-2:#2a3142;--text:#e8eaf0;--text-2:#9aa3b8;--text-3:#5b6275;--accent:#00d4a8;--warn:#ffb547;--err:#ff5b6b;--info:#7c8df0;--grad-1:linear-gradient(135deg,#00d4a8 0%,#00b8e5 100%);--grad-2:linear-gradient(135deg,#7c8df0 0%,#b06ef5 100%);--grad-3:linear-gradient(135deg,#ffb547 0%,#ff7a5b 100%);--grad-4:linear-gradient(135deg,#ff5b6b 0%,#d04ddb 100%)}
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:var(--bg);color:var(--text);font-family:'Inter',-apple-system,sans-serif;-webkit-font-smoothing:antialiased}
body{background-image:radial-gradient(ellipse 80% 50% at 20% 0%,rgba(0,212,168,.08),transparent 50%),radial-gradient(ellipse 60% 50% at 90% 30%,rgba(124,141,240,.06),transparent 50%);min-height:100vh}
.mono{font-family:'JetBrains Mono',monospace}
header{display:flex;align-items:center;justify-content:space-between;padding:18px 32px;background:rgba(8,9,13,.7);border-bottom:1px solid var(--border);backdrop-filter:blur(20px);position:sticky;top:0;z-index:100}
.brand{display:flex;align-items:center;gap:14px}
.brand-logo{width:36px;height:36px;border-radius:9px;background:var(--grad-1);display:grid;place-items:center;box-shadow:0 8px 24px rgba(0,212,168,.25)}
.brand-logo svg{width:18px;height:18px;color:#052e1f}
.brand h1{font-size:15px;font-weight:600}
.brand-sub{font-size:11px;color:var(--text-3);margin-top:1px;font-weight:500}
.header-right{display:flex;align-items:center;gap:12px}
.status-chip{display:flex;align-items:center;gap:8px;padding:6px 12px;background:var(--card);border:1px solid var(--border);border-radius:100px;font-size:12px;color:var(--text-2)}
.status-dot{width:6px;height:6px;border-radius:50%;background:var(--accent);box-shadow:0 0 0 3px rgba(0,212,168,.15);animation:pulse 2s infinite}
@keyframes pulse{0%,100%{box-shadow:0 0 0 3px rgba(0,212,168,.15)}50%{box-shadow:0 0 0 6px rgba(0,212,168,.05)}}
.btn{padding:8px 16px;border-radius:7px;font-size:13px;font-weight:500;border:1px solid var(--border-2);background:var(--card);color:var(--text);cursor:pointer;font-family:inherit;transition:all .15s;display:inline-flex;align-items:center;gap:6px}
.btn:hover{border-color:var(--accent)}
.btn-primary{background:var(--grad-1);color:#04211a;border:none;font-weight:600}
.icon{width:14px;height:14px}
main{padding:28px 32px 80px;max-width:1600px;margin:0 auto}
.section-label{font-size:10px;font-weight:600;color:var(--text-3);letter-spacing:1.5px;text-transform:uppercase;margin-bottom:12px}
.kpi-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:14px;margin-bottom:32px}
.kpi{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:20px;position:relative;overflow:hidden;transition:all .2s}
.kpi:hover{transform:translateY(-2px)}
.kpi::before{content:'';position:absolute;top:0;left:0;right:0;height:1px;background:var(--grad,var(--grad-1));opacity:.7}
.kpi-icon-wrap{width:32px;height:32px;border-radius:8px;display:grid;place-items:center;margin-bottom:14px;background:var(--icon-bg);color:var(--icon-fg)}
.kpi-icon-wrap svg{width:16px;height:16px}
.kpi-label{font-size:11px;color:var(--text-2);margin-bottom:6px;font-weight:500}
.kpi-value{font-size:30px;font-weight:700;letter-spacing:-1px;display:flex;align-items:baseline;gap:4px}
.kpi-unit{font-size:14px;color:var(--text-2);font-weight:500}
.kpi-sub{font-size:11px;color:var(--text-3);margin-top:8px}
.filter-bar{display:flex;gap:12px;flex-wrap:wrap;padding:14px 16px;background:var(--card);border:1px solid var(--border);border-radius:12px;margin-bottom:24px;align-items:end;position:sticky;top:76px;z-index:50}
.filter-group{display:flex;flex-direction:column;gap:6px;min-width:140px}
.filter-group label{font-size:10px;color:var(--text-3);font-weight:600;letter-spacing:1px;text-transform:uppercase}
.filter-group select{background:var(--bg-2);border:1px solid var(--border);color:var(--text);padding:8px 10px;border-radius:7px;font-family:inherit;font-size:13px}
.filter-actions{margin-left:auto;display:flex;gap:8px}
.insights-row{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:16px;margin-bottom:32px}
.insight-card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:20px}
.insight-card.warn{border-color:rgba(255,181,71,.3)}
.insight-card.err{border-color:rgba(255,91,107,.3)}
.insight-card.ok{border-color:rgba(0,212,168,.3)}
.insight-num{font-size:36px;font-weight:800;letter-spacing:-1.5px;line-height:1;margin-bottom:8px}
.insight-num.warn{color:var(--warn)}.insight-num.err{color:var(--err)}.insight-num.ok{color:var(--accent)}
.insight-title{font-size:14px;font-weight:600;margin-bottom:4px}
.insight-desc{font-size:12px;color:var(--text-2)}
.card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:22px}
.card-header{display:flex;justify-content:space-between;margin-bottom:20px}
.card-title{font-size:14px;font-weight:600}
.card-subtitle{font-size:12px;color:var(--text-2);margin-top:3px}
.charts-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:16px;margin-bottom:32px}
.chart-wrap{position:relative;height:260px}
.section-tabs{background:var(--card);border:1px solid var(--border);border-radius:12px;overflow:hidden}
.tab-bar{display:flex;border-bottom:1px solid var(--border);padding:0 8px;gap:2px;overflow-x:auto}
.tab{padding:14px 18px;cursor:pointer;font-size:13px;font-weight:500;color:var(--text-2);border-bottom:2px solid transparent;display:flex;align-items:center;gap:8px;white-space:nowrap}
.tab:hover{color:var(--text)}.tab.active{color:var(--text);border-bottom-color:var(--accent)}
.tab-badge{background:var(--bg-2);padding:2px 7px;border-radius:10px;font-size:10px;font-family:'JetBrains Mono',monospace;color:var(--text-2);font-weight:600}
.tab.active .tab-badge{background:rgba(0,212,168,.15);color:var(--accent)}
.tab-content{padding:20px}
.search-input{flex:1;min-width:240px;background:var(--bg-2);border:1px solid var(--border);color:var(--text);padding:9px 12px 9px 36px;border-radius:8px;font-size:13px;font-family:inherit;margin-bottom:14px;background-image:url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16' viewBox='0 0 24 24' fill='none' stroke='%235b6275' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><circle cx='11' cy='11' r='8'/><path d='m21 21-4.3-4.3'/></svg>");background-repeat:no-repeat;background-position:12px center}
.table-wrap{overflow-x:auto;border-radius:8px;border:1px solid var(--border);max-height:580px;overflow-y:auto;background:var(--bg-2)}
table{width:100%;border-collapse:collapse;font-size:13px}
thead{position:sticky;top:0;z-index:1;background:var(--card-2)}
th{text-align:left;padding:11px 14px;font-weight:600;font-size:10px;text-transform:uppercase;letter-spacing:1px;color:var(--text-3);border-bottom:1px solid var(--border);white-space:nowrap;cursor:pointer}
th:hover{color:var(--accent)}
td{padding:11px 14px;border-bottom:1px solid var(--border);white-space:nowrap;color:var(--text-2)}
td.primary{color:var(--text);font-weight:500}
td .mono{font-family:'JetBrains Mono',monospace;font-size:12px}
tbody tr:hover{background:var(--card-hover)}
.pill{display:inline-flex;align-items:center;gap:5px;padding:3px 9px;border-radius:5px;font-size:11px;font-weight:600}
.pill::before{content:'';width:5px;height:5px;border-radius:50%;background:currentColor}
.pill-ok{background:rgba(0,212,168,.12);color:var(--accent)}
.pill-warn{background:rgba(255,181,71,.12);color:var(--warn)}
.pill-err{background:rgba(255,91,107,.12);color:var(--err)}
.pill-info{background:rgba(124,141,240,.12);color:var(--info)}
.pill-neutral{background:rgba(154,163,184,.1);color:var(--text-2)}
.pill-neutral::before{display:none}
.empty-state{padding:60px 20px;text-align:center;color:var(--text-3)}
.empty-state h3{font-size:15px;color:var(--text-2);margin-bottom:6px}
.empty-state p{font-size:13px;max-width:380px;margin:0 auto}
footer{padding:28px 32px;text-align:center;font-size:12px;color:var(--text-3)}
</style></head><body>
<header><div class="brand"><div class="brand-logo"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5"><rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/></svg></div><div><h1>Azure VM Inventory</h1><div class="brand-sub">Generated __GENERATED__ &middot; __SUB_LIST__</div></div></div>
<div class="header-right"><div class="status-chip"><span class="status-dot"></span><span>__VM_COUNT__ VMs</span></div><button class="btn btn-primary" id="exportCsv">Export filtered</button></div></header>
<main>
<div class="section-label">Overview</div>
<div class="kpi-grid" id="kpiGrid"></div>
<div class="filter-bar">
<div class="filter-group"><label>Subscription</label><select id="fSub"><option value="">All</option></select></div>
<div class="filter-group"><label>Environment</label><select id="fEnv"><option value="">All</option></select></div>
<div class="filter-group"><label>OS</label><select id="fOS"><option value="">All</option></select></div>
<div class="filter-group"><label>State</label><select id="fPower"><option value="">All</option></select></div>
<div class="filter-group"><label>Region</label><select id="fLoc"><option value="">All</option></select></div>
<div class="filter-actions"><button class="btn" id="clearFilters">Clear</button></div>
</div>
<div class="section-label">Health insights</div>
<div class="insights-row" id="insightsRow"></div>
<div class="section-label">Distribution</div>
<div class="charts-grid">
<div class="card"><div class="card-header"><div><div class="card-title">Regional footprint</div><div class="card-subtitle">VMs per Azure region</div></div></div><div class="chart-wrap"><canvas id="chartRegion"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Top VM SKUs</div><div class="card-subtitle">Most-used compute sizes</div></div></div><div class="chart-wrap"><canvas id="chartSize"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Operating systems</div><div class="card-subtitle">Windows vs Linux</div></div></div><div class="chart-wrap"><canvas id="chartOS"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Power state</div><div class="card-subtitle">Running vs stopped</div></div></div><div class="chart-wrap"><canvas id="chartPower"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Backup protection</div><div class="card-subtitle">VMs covered by Azure Backup</div></div></div><div class="chart-wrap"><canvas id="chartBackup"></canvas></div></div>
<div class="card"><div class="card-header"><div><div class="card-title">Storage leaders</div><div class="card-subtitle">Top 10 by total GB</div></div></div><div class="chart-wrap"><canvas id="chartStorage"></canvas></div></div>
</div>
<div class="section-label">Detail</div>
<div class="section-tabs">
<div class="tab-bar">
<div class="tab active" data-tab="vms">Virtual Machines<span class="tab-badge" id="badge-vms">0</span></div>
<div class="tab" data-tab="disks">Disks<span class="tab-badge" id="badge-disks">0</span></div>
<div class="tab" data-tab="sql">SQL Instances<span class="tab-badge" id="badge-sql">0</span></div>
</div>
<div class="tab-content" id="tab-vms">
<input class="search-input" id="searchVm" placeholder="Search VMs..."/>
<div class="table-wrap"><table id="vmTable"></table></div>
</div>
<div class="tab-content" id="tab-disks" style="display:none"><div class="table-wrap"><table id="diskTable"></table></div></div>
<div class="tab-content" id="tab-sql" style="display:none"><div class="table-wrap"><table id="sqlTable"></table></div></div>
</div>
</main>
<footer>Generated locally &middot; All data embedded</footer>
<script>
const EMBEDDED_VMS=__VMS__;const EMBEDDED_DISKS=__DISKS__;const EMBEDDED_SQL=__SQL__;
const state={vms:EMBEDDED_VMS,disks:EMBEDDED_DISKS,sql:EMBEDDED_SQL,charts:{},sort:{col:null,dir:1}};
const COLORS={emerald:'#00d4a8',sky:'#00b8e5',violet:'#7c8df0',purple:'#b06ef5',amber:'#ffb547',orange:'#ff7a5b',rose:'#ff5b6b',pink:'#d04ddb',lime:'#9be36e',teal:'#3dd5c5'};
const PALETTE=Object.values(COLORS);
Chart.defaults.color='#9aa3b8';Chart.defaults.borderColor='#1f2533';Chart.defaults.font.family="'Inter',sans-serif";Chart.defaults.font.size=11;
function num(v){const n=parseFloat(v);return isNaN(n)?0:n}
function bool(v){if(v===true)return true;if(v===false)return false;const s=String(v).toLowerCase().trim();return s==='true'||s==='yes'||s==='1'}
function getEnv(t){if(!t)return'untagged';const m=String(t).match(/env\s*=\s*([^;,]+)/i);return m?m[1].trim().toLowerCase():'untagged'}
function uniq(a){return[...new Set(a.filter(v=>v!==''&&v!=null))].sort()}
function fmt(n){return n==null||isNaN(n)?'—':Number(n).toLocaleString()}
function fill(id,vals){const s=document.getElementById(id);while(s.options.length>1)s.remove(1);vals.forEach(v=>{const o=document.createElement('option');o.value=v;o.textContent=v;s.appendChild(o)})}
function pill(t,k){return`<span class="pill pill-${k}">${t}</span>`}
function vmStorage(r){let t=num(r.OSDiskSizeGB);for(const m of String(r.DataDisks||'').matchAll(/\((\d+(?:\.\d+)?)GB/g)){t+=num(m[1])}return t}
state.vms.forEach(v=>{const i=String(v.OSImage||'').toLowerCase();if(!bool(v.SQLInstalled)&&(i.includes('sqlserver')||i.includes('mssql'))){v.SQLInstalled='Yes';v.SQLSummary=v.SQLSummary||'(Detected from image)'}});
function filtered(){const f={sub:document.getElementById('fSub').value,env:document.getElementById('fEnv').value,os:document.getElementById('fOS').value,power:document.getElementById('fPower').value,loc:document.getElementById('fLoc').value};return state.vms.filter(v=>(!f.sub||v.Subscription===f.sub)&&(!f.env||getEnv(v.Tags)===f.env)&&(!f.os||v.OSType===f.os)&&(!f.power||v.PowerState===f.power)&&(!f.loc||v.Location===f.loc))}
function renderKPIs(rows){const total=rows.length,running=rows.filter(r=>/running/i.test(r.PowerState)).length;const cpu=rows.reduce((s,r)=>s+num(r.CPUCores),0);const ram=rows.reduce((s,r)=>s+num(r.RAM_GB),0);const storage=rows.reduce((s,r)=>s+vmStorage(r),0);const sql=rows.filter(r=>bool(r.SQLInstalled)).length;const backup=rows.filter(r=>bool(r.BackupEnabled)).length;const bp=total?Math.round(backup/total*100):0;
const ic={server:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="2" width="20" height="8" rx="2"/><rect x="2" y="14" width="20" height="8" rx="2"/></svg>',cpu:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="4" y="4" width="16" height="16" rx="2"/><rect x="9" y="9" width="6" height="6"/></svg>',ram:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M6 19V5h12v14"/></svg>',disk:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/></svg>',sql:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M21 12c0 1.66-4 3-9 3s-9-1.34-9-3"/></svg>',shield:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/></svg>'};
const kpis=[{label:'Total VMs',value:total,sub:`${running} active`,icon:ic.server,color:'emerald',grad:'var(--grad-1)'},{label:'vCPU Cores',value:fmt(cpu),sub:'across fleet',icon:ic.cpu,color:'sky',grad:'var(--grad-1)'},{label:'Memory',value:fmt(Math.round(ram)),unit:'GB',sub:'RAM provisioned',icon:ic.ram,color:'violet',grad:'var(--grad-2)'},{label:'Storage',value:fmt(Math.round(storage)),unit:'GB',sub:'disk allocated',icon:ic.disk,color:'amber',grad:'var(--grad-3)'},{label:'SQL Servers',value:sql,sub:`${state.sql.length} instances`,icon:ic.sql,color:'rose',grad:'var(--grad-4)'},{label:'Protected',value:`${bp}%`,sub:`${backup}/${total} backed up`,icon:ic.shield,color:bp>=80?'emerald':bp>=50?'amber':'rose',grad:bp>=80?'var(--grad-1)':bp>=50?'var(--grad-3)':'var(--grad-4)'}];
const cm={emerald:['rgba(0,212,168,.12)','#00d4a8'],sky:['rgba(0,184,229,.12)','#00b8e5'],violet:['rgba(124,141,240,.12)','#7c8df0'],amber:['rgba(255,181,71,.12)','#ffb547'],rose:['rgba(255,91,107,.12)','#ff5b6b']};
document.getElementById('kpiGrid').innerHTML=kpis.map(k=>{const[bg,fg]=cm[k.color];return`<div class="kpi" style="--grad:${k.grad};--icon-bg:${bg};--icon-fg:${fg}"><div class="kpi-icon-wrap">${k.icon}</div><div class="kpi-label">${k.label}</div><div class="kpi-value">${k.value}${k.unit?`<span class="kpi-unit">${k.unit}</span>`:''}</div><div class="kpi-sub">${k.sub}</div></div>`}).join('')}
function renderInsights(rows){const stopped=rows.filter(r=>!/running/i.test(r.PowerState)).length;const unprotected=rows.filter(r=>!bool(r.BackupEnabled)).length;const pending=rows.filter(r=>bool(r.PendingReboot)).length;const pip=rows.filter(r=>String(r.PublicIPs||'').trim()).length;const c=[{n:stopped,t:'Stopped VMs',d:'Allocated but not running',cls:stopped>0?'warn':'ok'},{n:unprotected,t:'Unprotected VMs',d:'Not configured with Azure Backup',cls:unprotected>0?'err':'ok'},{n:pending,t:'Pending reboot',d:'Patches require restart',cls:pending>0?'warn':'ok'},{n:pip,t:'Public IPs exposed',d:'VMs reachable from internet',cls:pip>0?'warn':'ok'}];document.getElementById('insightsRow').innerHTML=c.map(x=>`<div class="insight-card ${x.cls}"><div class="insight-num ${x.cls}">${x.n}</div><div class="insight-title">${x.t}</div><div class="insight-desc">${x.d}</div></div>`).join('')}
function destroyChart(id){if(state.charts[id]){state.charts[id].destroy();delete state.charts[id]}}
function tally(rows,key,fn){const m=new Map();rows.forEach(r=>{let k=fn?fn(r):r[key];if(k===''||k==null)k='(none)';m.set(k,(m.get(k)||0)+1)});return[...m.entries()].sort((a,b)=>b[1]-a[1])}
function barChart(id,data,color,h){destroyChart(id);const ctx=document.getElementById(id).getContext('2d');const g=ctx.createLinearGradient(0,0,h?400:0,h?0:260);g.addColorStop(0,color);g.addColorStop(1,color+'60');state.charts[id]=new Chart(ctx,{type:'bar',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:g,borderRadius:4,maxBarThickness:22}]},options:{indexAxis:h?'y':'x',maintainAspectRatio:false,plugins:{legend:{display:false}},scales:{x:{grid:{color:'#1f2533'}},y:{grid:{color:'#1f2533'}}}}})}
function donutChart(id,data){destroyChart(id);const ctx=document.getElementById(id).getContext('2d');state.charts[id]=new Chart(ctx,{type:'doughnut',data:{labels:data.map(d=>d[0]),datasets:[{data:data.map(d=>d[1]),backgroundColor:PALETTE,borderColor:'#11141c',borderWidth:3}]},options:{maintainAspectRatio:false,cutout:'68%',plugins:{legend:{position:'right',labels:{boxWidth:10,padding:12}}}}})}
function renderCharts(rows){barChart('chartRegion',tally(rows,'Location'),COLORS.emerald);barChart('chartSize',tally(rows,'VMSize').slice(0,8),COLORS.sky);donutChart('chartOS',tally(rows,'OSType'));donutChart('chartPower',tally(rows,'PowerState'));donutChart('chartBackup',[['Protected',rows.filter(r=>bool(r.BackupEnabled)).length],['Unprotected',rows.filter(r=>!bool(r.BackupEnabled)).length]]);barChart('chartStorage',rows.map(r=>[r.VMName||'(unnamed)',vmStorage(r)]).sort((a,b)=>b[1]-a[1]).slice(0,10),COLORS.amber,true)}
const vmCols=[{k:'VMName',label:'VM Name',primary:true},{k:'Hostname',label:'Hostname'},{k:'PrivateIPs',label:'Private IP',mono:true},{k:'OSType',label:'OS'},{k:'VMSize',label:'Size',mono:true},{k:'CPUCores',label:'vCPU'},{k:'RAM_GB',label:'RAM',render:v=>v?`${v} GB`:'—'},{k:'Location',label:'Region'},{k:'PowerState',label:'State',render:v=>/running/i.test(v)?pill('Running','ok'):/deallocated/i.test(v)?pill('Deallocated','neutral'):/stopped/i.test(v)?pill('Stopped','neutral'):pill(v||'?','warn')},{k:'SQLInstalled',label:'SQL',render:v=>bool(v)?pill('SQL','info'):'—'},{k:'BackupEnabled',label:'Backup',render:v=>bool(v)?pill('On','ok'):pill('Off','err')},{k:'PendingReboot',label:'Reboot',render:v=>bool(v)?pill('Pending','warn'):'—'},{k:'Subscription',label:'Subscription'}];
function renderTable(){const rows=filtered();const term=document.getElementById('searchVm').value.toLowerCase().trim();let view=term?rows.filter(r=>Object.values(r).some(v=>String(v).toLowerCase().includes(term))):rows;if(state.sort.col){view=[...view].sort((a,b)=>{const av=a[state.sort.col],bv=b[state.sort.col];const an=parseFloat(av),bn=parseFloat(bv);if(!isNaN(an)&&!isNaN(bn))return(an-bn)*state.sort.dir;return String(av).localeCompare(String(bv))*state.sort.dir})}
const head='<thead><tr>'+vmCols.map(c=>`<th data-col="${c.k}">${c.label}</th>`).join('')+'</tr></thead>';
const body='<tbody>'+view.map(r=>'<tr>'+vmCols.map(c=>{const val=r[c.k]===''||r[c.k]==null?'—':r[c.k];const cls=(c.primary?'primary ':'')+(c.mono?'mono':'');const inner=c.render?c.render(r[c.k]):(c.mono?`<span class="mono">${val}</span>`:val);return`<td class="${cls}">${inner}</td>`}).join('')+'</tr>').join('')+'</tbody>';
document.getElementById('vmTable').innerHTML=head+body;document.getElementById('badge-vms').textContent=view.length;
document.querySelectorAll('#vmTable th').forEach(th=>th.addEventListener('click',()=>{const c=th.dataset.col;if(state.sort.col===c)state.sort.dir*=-1;else{state.sort.col=c;state.sort.dir=1}renderTable()}))}
function emptyTable(t,d){return`<tbody><tr><td><div class="empty-state"><h3>${t}</h3><p>${d}</p></div></td></tr></tbody>`}
function renderDiskTable(){const vmNames=new Set(filtered().map(r=>r.VMName));const view=state.disks.filter(d=>vmNames.has(d.VMName));if(state.disks.length===0){document.getElementById('diskTable').innerHTML=emptyTable('No disk data','No disk rows in this dataset.');document.getElementById('badge-disks').textContent=0;return}const cols=['Subscription','VMName','DiskName','Role','SizeGB','SkuType','LUN','Encryption','Caching'];document.getElementById('diskTable').innerHTML='<thead><tr>'+cols.map(c=>`<th>${c}</th>`).join('')+'</tr></thead><tbody>'+view.map(r=>'<tr>'+cols.map(c=>{let v=r[c]===''||r[c]==null?'—':r[c];if(c==='Role')v=pill(v,v==='OS'?'info':'neutral');return`<td>${v}</td>`}).join('')+'</tr>').join('')+'</tbody>';document.getElementById('badge-disks').textContent=view.length}
function renderSqlTable(){const vmNames=new Set(filtered().map(r=>r.VMName));const sqlRows=state.sql.filter(s=>vmNames.has(s.VMName));const have=new Set(sqlRows.map(s=>s.VMName));const synthetic=filtered().filter(v=>bool(v.SQLInstalled)&&!have.has(v.VMName)).map(v=>({Subscription:v.Subscription,VMName:v.VMName,Hostname:v.Hostname,Instance:'(Image-detected)',Edition:v.OSImage,Version:v.SQLSummary||'',ServiceState:v.PowerState,Databases:'',DetectedFrom:'Image'}));const combined=[...sqlRows,...synthetic];if(combined.length===0){document.getElementById('sqlTable').innerHTML=emptyTable('No SQL detected','No SQL Server found via any path: registry, services, processes, ports, files, or image metadata.');document.getElementById('badge-sql').textContent=0;return}const cols=['Subscription','VMName','Hostname','Instance','Edition','Version','ServiceState','Databases','DetectedFrom'];document.getElementById('sqlTable').innerHTML='<thead><tr>'+cols.map(c=>`<th>${c}</th>`).join('')+'</tr></thead><tbody>'+combined.map(r=>'<tr>'+cols.map(c=>{let v=r[c]===''||r[c]==null?'—':r[c];if(c==='ServiceState')return`<td>${/running|active/i.test(v)?pill(v,'ok'):pill(v||'?','neutral')}</td>`;if(c==='DetectedFrom')return`<td>${pill(v,'info')}</td>`;return`<td>${v}</td>`}).join('')+'</tr>').join('')+'</tbody>';document.getElementById('badge-sql').textContent=combined.length}
function exportFiltered(){const rows=filtered();if(rows.length===0){alert('Nothing to export.');return}const h=Object.keys(rows[0]);const csv=[h.join(',')].concat(rows.map(r=>h.map(k=>{const v=r[k]==null?'':String(r[k]);return /[",\n]/.test(v)?`"${v.replace(/"/g,'""')}"`:v}).join(','))).join('\n');const b=new Blob([csv],{type:'text/csv;charset=utf-8'});const u=URL.createObjectURL(b);const a=document.createElement('a');a.href=u;a.download=`vm_inventory_${Date.now()}.csv`;a.click();URL.revokeObjectURL(u)}
function renderAll(){const r=filtered();renderKPIs(r);renderInsights(r);renderCharts(r);renderTable();renderDiskTable();renderSqlTable()}
document.addEventListener('DOMContentLoaded',()=>{fill('fSub',uniq(state.vms.map(v=>v.Subscription)));fill('fEnv',uniq(state.vms.map(v=>getEnv(v.Tags))));fill('fOS',uniq(state.vms.map(v=>v.OSType)));fill('fPower',uniq(state.vms.map(v=>v.PowerState)));fill('fLoc',uniq(state.vms.map(v=>v.Location)));['fSub','fEnv','fOS','fPower','fLoc'].forEach(id=>document.getElementById(id).addEventListener('change',renderAll));document.getElementById('clearFilters').addEventListener('click',()=>{['fSub','fEnv','fOS','fPower','fLoc'].forEach(id=>document.getElementById(id).value='');document.getElementById('searchVm').value='';renderAll()});document.getElementById('searchVm').addEventListener('input',renderTable);document.getElementById('exportCsv').addEventListener('click',exportFiltered);document.querySelectorAll('.tab').forEach(t=>t.addEventListener('click',()=>{document.querySelectorAll('.tab').forEach(x=>x.classList.remove('active'));t.classList.add('active');['vms','disks','sql'].forEach(n=>document.getElementById('tab-'+n).style.display=n===t.dataset.tab?'block':'none')}));renderAll()});
</script></body></html>
'@

$dashboardHtml = $htmlTemplate.Replace('__VMS__',$vmJson).Replace('__DISKS__',$diskJson).Replace('__SQL__',$sqlJson).Replace('__GENERATED__',$genAt).Replace('__VM_COUNT__',"$($vmInventory.Count)").Replace('__SUB_LIST__',$subList)
$dashboardPath = Join-Path $OutputPath 'Dashboard.html'
[System.IO.File]::WriteAllText($dashboardPath, $dashboardHtml, [System.Text.UTF8Encoding]::new($false))

Write-Host "`n========== DONE ==========" -ForegroundColor Green
Write-Host "VMs:       $($vmInventory.Count)   -> $vmCsv"
Write-Host "Disks:     $($diskInventory.Count) -> $diskCsv"
Write-Host "SQL:       $($sqlInventory.Count)  -> $sqlCsv"
Write-Host "Dashboard:                  -> $dashboardPath" -ForegroundColor Cyan

# Detection summary
$azureDet = ($sqlInventory | Where-Object DetectedFrom -notlike 'InGuest*').Count
$registryDet = ($sqlInventory | Where-Object DetectedFrom -eq 'InGuest-Registry').Count
$serviceDet = ($sqlInventory | Where-Object DetectedFrom -eq 'InGuest-Service').Count
$evidenceDet = ($sqlInventory | Where-Object DetectedFrom -eq 'InGuest-Evidence-only').Count
$linuxDet = ($sqlInventory | Where-Object DetectedFrom -eq 'InGuest-Linux').Count
Write-Host "`nSQL Detection breakdown:" -ForegroundColor Cyan
Write-Host "  Azure metadata (image/provider) : $azureDet"
Write-Host "  In-guest registry               : $registryDet"
Write-Host "  In-guest service                : $serviceDet"
Write-Host "  In-guest evidence-only          : $evidenceDet"
Write-Host "  Linux                           : $linuxDet"

if (Test-Path $errorLog) { Write-Host "`nLog: $errorLog" -ForegroundColor Yellow }
Write-Host "`n>> Open Dashboard.html to view <<" -ForegroundColor Green
