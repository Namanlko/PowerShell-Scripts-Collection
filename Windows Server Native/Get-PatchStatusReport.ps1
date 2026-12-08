<#
.SYNOPSIS
    Shows when each server was last patched and whether a reboot is pending.

.DESCRIPTION
    Uses Win32_QuickFixEngineering over CIM (works on 5.1 and 7) to find the most
    recent installed update per server, and flags servers whose last patch is older
    than a threshold. Note: this reflects hotfix/KB history; it does not query
    Windows Update for *missing* updates.

.PARAMETER ComputerName
    Target servers. Default: local computer.

.PARAMETER ListPath
    Optional text file of server names (one per line, # comments allowed).

.PARAMETER MaxPatchAgeDays
    Flag servers whose newest patch is older than this. Default 45.

.PARAMETER Credential
    Optional alternate credentials.

.PARAMETER OutputCsvPath
    Optional CSV output path.

.EXAMPLE
    .\Get-PatchStatusReport.ps1 -ListPath .\servers.txt -OutputCsvPath .\patches.csv
#>
[CmdletBinding()]
param(
    [string[]]$ComputerName = $env:COMPUTERNAME,

    [string]$ListPath,

    [ValidateRange(1, 3650)]
    [int]$MaxPatchAgeDays = 45,

    [System.Management.Automation.PSCredential]$Credential,

    [string]$OutputCsvPath
)

$targets = [System.Collections.Generic.List[string]]::new()
$ComputerName | Where-Object { $_ } | ForEach-Object { $targets.Add($_.Trim()) }
if ($ListPath) {
    if (-not (Test-Path -LiteralPath $ListPath -PathType Leaf)) { Write-Error "List file not found: $ListPath"; return }
    Get-Content -LiteralPath $ListPath | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { $targets.Add($_) }
}

$rebootCheck = {
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

$report = foreach ($server in ($targets | Select-Object -Unique)) {
    $isLocal = $server -in @('.', 'localhost', $env:COMPUTERNAME)
    $session = $null
    try {
        $cim = @{ ErrorAction = 'Stop' }
        if (-not $isLocal) {
            $sp = @{ ComputerName = $server; ErrorAction = 'Stop' }
            if ($Credential) { $sp.Credential = $Credential }
            $session = New-CimSession @sp
            $cim.CimSession = $session
        }

        $os   = Get-CimInstance -ClassName Win32_OperatingSystem @cim
        $fixes = @(Get-CimInstance -ClassName Win32_QuickFixEngineering @cim | Where-Object InstalledOn)
        $last = $fixes | Sort-Object InstalledOn -Descending | Select-Object -First 1

        try {
            if ($isLocal) { $pending = & $rebootCheck }
            else {
                $ic = @{ ComputerName = $server; ScriptBlock = $rebootCheck; ErrorAction = 'Stop' }
                if ($Credential) { $ic.Credential = $Credential }
                $pending = Invoke-Command @ic
            }
        }
        catch { $pending = 'Unknown' }

        $age = if ($last) { [int]((Get-Date) - $last.InstalledOn).TotalDays } else { $null }
        [PSCustomObject]@{
            ComputerName  = $server
            OS            = $os.Caption
            LastBoot      = $os.LastBootUpTime
            LastPatchKB   = $last.HotFixID
            LastPatchDate = $last.InstalledOn
            PatchAgeDays  = $age
            PatchCount    = $fixes.Count
            PendingReboot = $pending
            Status        = if ($null -eq $age) { 'No patch history' } elseif ($age -gt $MaxPatchAgeDays) { 'Out of date' } else { 'OK' }
        }
    }
    catch {
        [PSCustomObject]@{
            ComputerName = $server; OS = $null; LastBoot = $null; LastPatchKB = $null; LastPatchDate = $null
            PatchAgeDays = $null; PatchCount = $null; PendingReboot = $null; Status = "Unreachable: $($_.Exception.Message)"
        }
    }
    finally {
        if ($session) { Remove-CimSession $session -ErrorAction SilentlyContinue }
    }
}

$report = @($report | Sort-Object PatchAgeDays -Descending)
$report | Format-Table ComputerName, LastPatchKB, LastPatchDate, PatchAgeDays, PendingReboot, Status -AutoSize

if ($OutputCsvPath) {
    $report | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "Report saved to: $OutputCsvPath" -ForegroundColor Cyan
}
