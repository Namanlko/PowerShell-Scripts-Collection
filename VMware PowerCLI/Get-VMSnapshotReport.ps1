#Requires -Modules VMware.PowerCLI
<#
.SYNOPSIS
    Finds VM snapshots older than N days.

.DESCRIPTION
    Old snapshots slow VMs down and quietly consume datastore space. This report
    lists each snapshot with its age and size so they can be reviewed and removed.
    The script is read-only; it never deletes anything.

.PARAMETER VCenterServer
    vCenter Server FQDN or IP.

.PARAMETER OlderThanDays
    Only report snapshots at least this old. Default 3. Use 0 for all snapshots.

.PARAMETER OutputCsvPath
    CSV output path. Defaults to a timestamped file in the current folder.

.PARAMETER Credential
    Optional vCenter credentials.

.EXAMPLE
    .\Get-VMSnapshotReport.ps1 -VCenterServer vcenter.contoso.com -OlderThanDays 7
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$VCenterServer,

    [ValidateRange(0, 3650)]
    [int]$OlderThanDays = 3,

    [string]$OutputCsvPath = ".\VMSnapshots_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv",

    [System.Management.Automation.PSCredential]$Credential
)

$weConnected = $false
try {
    if (-not ($global:DefaultVIServers | Where-Object { $_.Name -eq $VCenterServer -and $_.IsConnected })) {
        $connect = @{ Server = $VCenterServer; ErrorAction = 'Stop' }
        if ($Credential) { $connect.Credential = $Credential }
        $null = Connect-VIServer @connect
        $weConnected = $true
    }

    Write-Host 'Collecting snapshots...' -ForegroundColor Cyan
    $now    = Get-Date
    $cutoff = $now.AddDays(-$OlderThanDays)

    $report = Get-VM -Server $VCenterServer |
        Get-Snapshot |
        Where-Object { $_.Created -le $cutoff } |
        ForEach-Object {
            [PSCustomObject]@{
                VM          = $_.VM.Name
                Snapshot    = $_.Name
                Created     = $_.Created
                AgeDays     = [int]($now - $_.Created).TotalDays
                SizeGB      = [math]::Round($_.SizeGB, 2)
                IsCurrent   = $_.IsCurrent
                Description = $_.Description
            }
        } | Sort-Object AgeDays -Descending

    $report = @($report)
    if ($report.Count -eq 0) {
        Write-Host "No snapshots older than $OlderThanDays day(s)." -ForegroundColor Green
        return
    }

    $report | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
    $totalGB = [math]::Round(($report | Measure-Object SizeGB -Sum).Sum, 1)
    Write-Host "$($report.Count) snapshot(s), $totalGB GB total, exported to: $OutputCsvPath" -ForegroundColor Yellow
}
finally {
    if ($weConnected) { Disconnect-VIServer -Server $VCenterServer -Confirm:$false -ErrorAction SilentlyContinue | Out-Null }
}
