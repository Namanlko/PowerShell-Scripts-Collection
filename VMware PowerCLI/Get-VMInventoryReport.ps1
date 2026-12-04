#Requires -Modules VMware.PowerCLI
<#
.SYNOPSIS
    Exports a full VM inventory (power state, sizing, host, cluster, tools, IPs) to CSV.

.DESCRIPTION
    One row per VM. Cluster names are resolved from a host-to-cluster lookup table
    built once, instead of querying per VM, so it stays fast on large estates.

.PARAMETER VCenterServer
    vCenter Server FQDN or IP.

.PARAMETER PoweredOnOnly
    Only include powered-on VMs.

.PARAMETER OutputCsvPath
    CSV output path. Defaults to a timestamped file in the current folder.

.PARAMETER Credential
    Optional vCenter credentials.

.EXAMPLE
    .\Get-VMInventoryReport.ps1 -VCenterServer vcenter.contoso.com
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$VCenterServer,

    [switch]$PoweredOnOnly,

    [string]$OutputCsvPath = ".\VMInventory_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv",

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

    Write-Host 'Collecting hosts and VMs...' -ForegroundColor Cyan

    $hostToCluster = @{}
    foreach ($h in Get-VMHost -Server $VCenterServer) {
        $hostToCluster[$h.Name] = if ($h.Parent -and $h.Parent.GetType().Name -match 'Cluster') { $h.Parent.Name } else { '' }
    }

    $vms = Get-VM -Server $VCenterServer
    if ($PoweredOnOnly) { $vms = $vms | Where-Object PowerState -eq 'PoweredOn' }

    $report = foreach ($vm in $vms) {
        $guest = $vm.ExtensionData.Guest
        [PSCustomObject]@{
            Name             = $vm.Name
            PowerState       = $vm.PowerState
            Cluster          = $hostToCluster[$vm.VMHost.Name]
            VMHost           = $vm.VMHost.Name
            Folder           = $vm.Folder.Name
            NumCpu           = $vm.NumCpu
            MemoryGB         = [math]::Round($vm.MemoryGB, 1)
            ProvisionedGB    = [math]::Round($vm.ProvisionedSpaceGB, 1)
            UsedGB           = [math]::Round($vm.UsedSpaceGB, 1)
            GuestOS          = if ($guest.GuestFullName) { $guest.GuestFullName } else { $vm.ExtensionData.Config.GuestFullName }
            HardwareVersion  = $vm.HardwareVersion
            ToolsStatus      = $guest.ToolsStatus
            ToolsVersionStatus = $guest.ToolsVersionStatus2
            IPAddresses      = ($guest.Net.IpAddress | Where-Object { $_ -and $_ -notmatch ':' }) -join ';'
            Notes            = $vm.Notes
        }
    }

    $report = @($report | Sort-Object Name)
    $report | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "$($report.Count) VM(s) exported to: $OutputCsvPath" -ForegroundColor Green
}
finally {
    if ($weConnected) { Disconnect-VIServer -Server $VCenterServer -Confirm:$false -ErrorAction SilentlyContinue | Out-Null }
}
