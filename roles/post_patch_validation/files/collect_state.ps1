# Read-only collection of Windows host state for post_patch_validation.
# Returns a single ordered hashtable; every section is wrapped so one failing
# probe never breaks the whole run (the section then carries an 'error' key).
[CmdletBinding()]
param(
    [string]$DnsName = 'www.microsoft.com',
    [int]$HistoryDays = 30,
    [int]$PortMax = 49151,
    [bool]$PingGateway = $true
)

$ErrorActionPreference = 'Stop'
$Ansible.Changed = $false

function ConvertTo-Epoch([datetime]$Date) {
    if (-not $Date) { return 0 }
    return [int64]([DateTimeOffset]$Date.ToUniversalTime()).ToUnixTimeSeconds()
}

function Invoke-Section([scriptblock]$Block) {
    try { & $Block } catch { [ordered]@{ error = $_.Exception.Message } }
}

# Like Invoke-Section but always returns an array: PowerShell otherwise unrolls a
# one-element array into a single object, which the role would not see as a list.
function Invoke-ListSection([scriptblock]$Block) {
    try { , @(& $Block) } catch { [ordered]@{ error = $_.Exception.Message } }
}

$os = Get-CimInstance -ClassName Win32_OperatingSystem
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
$cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$since = (Get-Date).AddDays(-$HistoryDays)
$result = [ordered]@{}

# --- OS ----------------------------------------------------------------------
$result.os = [ordered]@{
    caption           = $os.Caption
    version           = $os.Version
    build             = [int]$cv.CurrentBuild
    ubr               = [int]$cv.UBR
    full_build        = '{0}.{1}' -f $os.Version, $cv.UBR
    display_version   = "$($cv.DisplayVersion)"
    installation_type = "$($cv.InstallationType)"
    last_boot         = $os.LastBootUpTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    last_boot_epoch   = ConvertTo-Epoch $os.LastBootUpTime
    now_epoch         = ConvertTo-Epoch (Get-Date)
    domain            = $cs.Domain
    part_of_domain    = [bool]$cs.PartOfDomain
    logical_cpus      = [int]$cs.NumberOfLogicalProcessors
}

# --- Pending reboot ------------------------------------------------------------
$result.reboot = Invoke-Section {
    $reasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'CBS RebootPending' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'WindowsUpdate RebootRequired' }
    $pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
    if ($pfro) { $reasons += 'PendingFileRenameOperations' }
    $active = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName').ComputerName
    $pending = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName').ComputerName
    if ($active -ne $pending) { $reasons += 'ComputerRenamePending' }
    [ordered]@{ reasons = @($reasons) }
}

# --- Installed hotfixes + update history ---------------------------------------
$result.hotfixes = Invoke-ListSection {
    @(Get-HotFix | ForEach-Object {
        $installed = ''
        try { if ($_.InstalledOn) { $installed = $_.InstalledOn.ToString('yyyy-MM-dd') } } catch { }
        [ordered]@{ id = $_.HotFixID; description = $_.Description; installed_on = $installed }
    })
}

$result.history = Invoke-ListSection {
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $total = $searcher.GetTotalHistoryCount()
    $entries = @()
    if ($total -gt 0) {
        foreach ($h in $searcher.QueryHistory(0, [Math]::Min($total, 200))) {
            if (-not $h.Title -or $h.Date -lt $since) { continue }
            $kb = ''
            if ($h.Title -match 'KB(\d{6,8})') { $kb = 'KB' + $Matches[1] }
            $res = switch ($h.ResultCode) { 1 { 'InProgress' } 2 { 'Succeeded' } 3 { 'SucceededWithErrors' } 4 { 'Failed' } 5 { 'Aborted' } default { "$($h.ResultCode)" } }
            $entries += [ordered]@{
                date   = $h.Date.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                title  = $h.Title
                kb     = $kb
                result = $res
                hresult = '0x{0:X8}' -f $h.HResult
            }
        }
    }
    $entries
}

# --- Services ------------------------------------------------------------------
$result.services = Invoke-Section {
    $all = @(Get-CimInstance -ClassName Win32_Service)
    $states = [ordered]@{}
    foreach ($s in $all) { $states[$s.Name] = "$($s.State)" }
    $autoStopped = @(foreach ($s in $all | Where-Object { $_.StartMode -eq 'Auto' -and $_.State -ne 'Running' }) {
        [ordered]@{
            name      = $s.Name
            display   = $s.DisplayName
            state     = "$($s.State)"
            delayed   = [bool]$s.DelayedAutoStart
            trigger   = [bool](Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)\TriggerInfo")
            exit_code = [int]$s.ExitCode
        }
    })
    [ordered]@{
        running      = @($all | Where-Object State -eq 'Running' | ForEach-Object Name | Sort-Object)
        states       = $states
        auto_stopped = $autoStopped
    }
}

# --- Disks / resources -------------------------------------------------------------
$result.disks = Invoke-ListSection {
    @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        [ordered]@{ drive = $_.DeviceID; label = "$($_.VolumeName)"; fs = "$($_.FileSystem)"; size = [int64]$_.Size; free = [int64]$_.FreeSpace }
    })
}

$result.resources = Invoke-Section {
    [ordered]@{
        mem_total_mb = [math]::Round($os.TotalVisibleMemorySize / 1024)
        mem_free_mb  = [math]::Round($os.FreePhysicalMemory / 1024)
        cpu_pct      = [int](Get-CimInstance -ClassName Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
    }
}

# --- Network -------------------------------------------------------------------------
$result.network = Invoke-Section {
    $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1
    $gw = if ($route) { $route.NextHop } else { '' }
    $gwPing = $null
    if ($gw -and $PingGateway) { $gwPing = [bool](Test-Connection -ComputerName $gw -Count 2 -Quiet -ErrorAction SilentlyContinue) }
    $resolved = ''
    try { $resolved = (Resolve-DnsName -Name $DnsName -ErrorAction Stop | Where-Object { $_.IPAddress } | Select-Object -First 1).IPAddress } catch { }
    $secure = $null
    if ($cs.PartOfDomain) { try { $secure = [bool](Test-ComputerSecureChannel) } catch { $secure = $false } }
    $primary = $null
    if ($route) { $primary = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1 }
    [ordered]@{
        gateway        = $gw
        gateway_ping   = $gwPing
        dns_name       = $DnsName
        dns_resolved   = "$resolved"
        dns_servers    = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object ServerAddresses | Select-Object -Unique)
        secure_channel = $secure
        interface      = if ($primary) { $primary.InterfaceAlias } else { '' }
        address        = if ($primary) { $primary.IPAddress } else { '' }
        listening      = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.LocalPort } | Where-Object { $_ -le $PortMax } | Sort-Object -Unique)
    }
}

# --- Time ---------------------------------------------------------------------------
$result.time = Invoke-Section {
    $status = (& w32tm /query /status 2>&1 | Out-String)
    $source = if ($status -match 'Source:\s*(.+)') { $Matches[1].Trim() } else { '' }
    $lastSync = if ($status -match 'Last Successful Sync Time:\s*(.+)') { $Matches[1].Trim() } else { '' }
    $syncEpoch = 0
    try { if ($lastSync) { $syncEpoch = ConvertTo-Epoch ([datetime]::Parse($lastSync)) } } catch { }
    [ordered]@{
        service    = "$((Get-Service W32Time -ErrorAction SilentlyContinue).Status)"
        source     = $source
        last_sync  = $lastSync
        sync_epoch = $syncEpoch
    }
}

# --- Security -----------------------------------------------------------------------
$result.defender = Invoke-Section {
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        [ordered]@{
            present     = $true
            am_enabled  = [bool]$mp.AMServiceEnabled
            rtp_enabled = [bool]$mp.RealTimeProtectionEnabled
            sig_age     = [int]$mp.AntivirusSignatureAge
            sig_version = "$($mp.AntivirusSignatureVersion)"
        }
    } catch { [ordered]@{ present = $false } }
}

$result.firewall = Invoke-Section {
    $profiles = [ordered]@{}
    Get-NetFirewallProfile | ForEach-Object { $profiles[$_.Name] = ("$($_.Enabled)" -eq 'True') }
    $profiles
}

# --- Event logs -------------------------------------------------------------------------
$result.events = Invoke-Section {
    $boot = $os.LastBootUpTime
    $fmt = {
        param($e)
        $line = ("$($e.Message)" -split "`r?`n")[0] -replace '\s+', ' '
        if ($line.Length -gt 160) { $line = $line.Substring(0, 160) }
        '{0} [{1}] {2}: {3}' -f $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'), $e.Id, $e.ProviderName, $line
    }
    $sys = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = $boot } -MaxEvents 500 -ErrorAction SilentlyContinue)
    $app = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = $boot } -MaxEvents 500 -ErrorAction SilentlyContinue)
    $unexpected = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 6008; StartTime = $boot.AddMinutes(-15) } -ErrorAction SilentlyContinue)
    $bugcheck = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1001; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; StartTime = $boot.AddMinutes(-15) } -ErrorAction SilentlyContinue)
    $wuFail = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 20; StartTime = $since } -ErrorAction SilentlyContinue)
    [ordered]@{
        system_errors      = $sys.Count
        system_samples     = @($sys | Select-Object -First 8 | ForEach-Object { & $fmt $_ })
        app_errors         = $app.Count
        app_samples        = @($app | Select-Object -First 8 | ForEach-Object { & $fmt $_ })
        unexpected_shutdown = $unexpected.Count
        bugcheck           = $bugcheck.Count
        bugcheck_samples   = @($bugcheck | Select-Object -First 3 | ForEach-Object { & $fmt $_ })
        wu_failures        = @($wuFail | Select-Object -First 10 | ForEach-Object {
            [ordered]@{ date = $_.TimeCreated.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); message = (("$($_.Message)" -split "`r?`n")[0]) }
        })
    }
}

# --- Applications -----------------------------------------------------------------------
$result.apps = Invoke-Section {
    $iis = $null
    if (Get-Service -Name W3SVC -ErrorAction SilentlyContinue) {
        try {
            Import-Module WebAdministration -ErrorAction Stop
            $iis = [ordered]@{
                sites = @(Get-Website | ForEach-Object { [ordered]@{ name = $_.Name; state = "$($_.State)" } })
                pools = @(Get-ChildItem IIS:\AppPools | ForEach-Object { [ordered]@{ name = $_.Name; state = "$($_.State)" } })
            }
        } catch { $iis = [ordered]@{ error = $_.Exception.Message; sites = @(); pools = @() } }
    }
    [ordered]@{
        iis = $iis
        sql = @(Get-Service -Name 'MSSQLSERVER', 'MSSQL$*', 'SQLSERVERAGENT', 'SQLAgent$*' -ErrorAction SilentlyContinue |
                ForEach-Object { [ordered]@{ name = $_.Name; state = "$($_.Status)"; start = "$($_.StartType)" } })
    }
}

$result
