<#
.SYNOPSIS
    One-line-per-server health check: reachability, uptime, CPU, memory, disk, services, pending reboot.

.DESCRIPTION
    Collects key health indicators from one or more Windows servers over CIM/WinRM
    and rolls them up into a status of Healthy, Warning or Critical.

    Checks:
      * Ping reachability
      * Uptime and OS
      * CPU load and memory usage
      * Lowest free-space % across fixed disks
      * Automatic-start services that are not running
      * Pending reboot (CBS, Windows Update, pending file rename)

    Thresholds are parameters. Remote servers need WinRM enabled and suitable rights.

.PARAMETER ComputerName
    Server names. Default: the local computer. Accepts pipeline input.

.PARAMETER ListPath
    Optional text file of server names (one per line, # comments allowed).

.PARAMETER Credential
    Optional alternate credentials for remote servers.

.PARAMETER DiskWarnPercent
    Warn when the lowest disk free-space % is at or below this (default 20).

.PARAMETER DiskCritPercent
    Critical when the lowest disk free-space % is at or below this (default 10).

.PARAMETER MemWarnPercent
    Warn when memory used % is at or above this (default 85).

.PARAMETER MemCritPercent
    Critical when memory used % is at or above this (default 95).

.PARAMETER CpuWarnPercent
    CPU-load warning threshold (default 90).

.PARAMETER UptimeWarnDays
    Warn when uptime exceeds this many days (default 60; 0 disables).

.PARAMETER ExcludeService
    Service names to ignore in the stopped-services check (common benign ones are pre-filled).

.PARAMETER OutputCsvPath
    Optional CSV output path.

.EXAMPLE
    .\Get-ServerHealthCheck.ps1 -ComputerName web01,web02,sql01 -OutputCsvPath .\health.csv
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromPipeline)]
    [string[]]$ComputerName = $env:COMPUTERNAME,

    [string]$ListPath,

    [System.Management.Automation.PSCredential]$Credential,

    [ValidateRange(1, 99)][int]$DiskWarnPercent = 20,
    [ValidateRange(1, 99)][int]$DiskCritPercent = 10,
    [ValidateRange(1, 100)][int]$MemWarnPercent = 85,
    [ValidateRange(1, 100)][int]$MemCritPercent = 95,
    [ValidateRange(1, 100)][int]$CpuWarnPercent = 90,
    [ValidateRange(0, 3650)][int]$UptimeWarnDays = 60,

    [string[]]$ExcludeService = @('sppsvc', 'RemoteRegistry', 'gupdate', 'gupdatem', 'MapsBroker', 'edgeupdate', 'edgeupdatem',
                                  'TrustedInstaller', 'clr_optimization_v4.0.30319_32', 'clr_optimization_v4.0.30319_64', 'CDPUserSvc*', 'WbioSrvc'),

    [string]$OutputCsvPath
)

begin {
    $targets = [System.Collections.Generic.List[string]]::new()

    function Get-ServerHealth {
        param([string]$Computer)

        $isLocal = $Computer -in @('.', 'localhost', $env:COMPUTERNAME)
        $row = [ordered]@{
            ComputerName   = $Computer
            Status         = 'Unknown'
            Reachable      = $false
            OS             = $null
            UptimeDays     = $null
            CpuPercent     = $null
            MemUsedPercent = $null
            LowestDiskFree = $null
            StoppedAutoSvc = $null
            PendingReboot  = $null
            Issues         = ''
        }
        $issues = [System.Collections.Generic.List[string]]::new()
        $level  = 0     # 0 healthy, 1 warning, 2 critical

        if (-not $isLocal -and -not (Test-Connection -ComputerName $Computer -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
            $row.Status = 'Critical'; $row.Issues = 'No ping response'
            return [PSCustomObject]$row
        }

        $session = $null
        try {
            $cim = @{ ErrorAction = 'Stop' }
            if (-not $isLocal) {
                $sp = @{ ComputerName = $Computer; ErrorAction = 'Stop' }
                if ($Credential) { $sp.Credential = $Credential }
                $session = New-CimSession @sp
                $cim.CimSession = $session
            }

            $os = Get-CimInstance -ClassName Win32_OperatingSystem @cim
            $row.Reachable = $true
            $row.OS = $os.Caption
            $row.UptimeDays = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)

            $memUsed = [math]::Round((($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100, 1)
            $row.MemUsedPercent = $memUsed
            if     ($memUsed -ge $MemCritPercent) { $level = [math]::Max($level, 2); $issues.Add("Memory $memUsed%") }
            elseif ($memUsed -ge $MemWarnPercent) { $level = [math]::Max($level, 1); $issues.Add("Memory $memUsed%") }

            $cpu = (Get-CimInstance -ClassName Win32_Processor @cim | Measure-Object -Property LoadPercentage -Average).Average
            $row.CpuPercent = [math]::Round($cpu, 0)
            if ($cpu -ge $CpuWarnPercent) { $level = [math]::Max($level, 1); $issues.Add("CPU $([math]::Round($cpu,0))%") }

            $disks = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' @cim | Where-Object Size)
            if ($disks) {
                $worst = $disks | Sort-Object { $_.FreeSpace / $_.Size } | Select-Object -First 1
                $pct = [math]::Round(($worst.FreeSpace / $worst.Size) * 100, 1)
                $row.LowestDiskFree = "$($worst.DeviceID) $pct%"
                if     ($pct -le $DiskCritPercent) { $level = [math]::Max($level, 2); $issues.Add("Disk $($worst.DeviceID) $pct% free") }
                elseif ($pct -le $DiskWarnPercent) { $level = [math]::Max($level, 1); $issues.Add("Disk $($worst.DeviceID) $pct% free") }
            }

            $stopped = @(
                Get-CimInstance -ClassName Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" @cim |
                    Where-Object { $n = $_.Name; -not ($ExcludeService | Where-Object { $n -like $_ }) } |
                    Select-Object -ExpandProperty Name
            )
            $row.StoppedAutoSvc = $stopped.Count
            if ($stopped.Count) {
                $level = [math]::Max($level, 1)
                $shown = ($stopped | Select-Object -First 5) -join ','
                $more  = if ($stopped.Count -gt 5) { '...' } else { '' }
                $issues.Add("Stopped services: $shown$more")
            }

            if ($UptimeWarnDays -gt 0 -and $row.UptimeDays -ge $UptimeWarnDays) {
                $level = [math]::Max($level, 1); $issues.Add("Uptime $($row.UptimeDays)d")
            }

            # Pending reboot check (runs on the target)
            $rebootCheck = {
                (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
                ($null -ne (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue))
            }
            try {
                if ($isLocal) { $pending = & $rebootCheck }
                else {
                    $ic = @{ ComputerName = $Computer; ScriptBlock = $rebootCheck; ErrorAction = 'Stop' }
                    if ($Credential) { $ic.Credential = $Credential }
                    $pending = Invoke-Command @ic
                }
                $row.PendingReboot = [bool]$pending
                if ($pending) { $level = [math]::Max($level, 1); $issues.Add('Reboot pending') }
            }
            catch { $row.PendingReboot = 'Unknown' }
        }
        catch {
            $level = 2
            $issues.Add("Query failed: $($_.Exception.Message)")
        }
        finally {
            if ($session) { Remove-CimSession $session -ErrorAction SilentlyContinue }
        }

        $row.Status = @('Healthy', 'Warning', 'Critical')[$level]
        $row.Issues = $issues -join '; '
        [PSCustomObject]$row
    }
}

process {
    foreach ($c in $ComputerName) { if ($c) { $targets.Add($c.Trim()) } }
}

end {
    if ($ListPath) {
        if (-not (Test-Path -LiteralPath $ListPath -PathType Leaf)) { Write-Error "List file not found: $ListPath"; return }
        Get-Content -LiteralPath $ListPath | ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { $targets.Add($_) }
    }

    $unique  = @($targets | Select-Object -Unique)
    $total   = $unique.Count
    $i       = 0
    $results = foreach ($t in $unique) {
        $i++
        Write-Progress -Activity 'Server health check' -Status "$t ($i of $total)" -PercentComplete (($i / $total) * 100)
        Get-ServerHealth -Computer $t
    }
    Write-Progress -Activity 'Server health check' -Completed

    $results | Format-Table ComputerName, Status, UptimeDays, CpuPercent, MemUsedPercent, LowestDiskFree, StoppedAutoSvc, PendingReboot, Issues -AutoSize -Wrap

    if ($OutputCsvPath) {
        $results | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host "Report saved to: $OutputCsvPath" -ForegroundColor Cyan
    }
    else {
        $results
    }
}
