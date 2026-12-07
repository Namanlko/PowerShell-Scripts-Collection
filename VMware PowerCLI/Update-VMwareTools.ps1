#Requires -Modules VMware.PowerCLI
<#
.SYNOPSIS
    Upgrades VMware Tools on powered-on VMs that need it.

.DESCRIPTION
    Targets powered-on VMs whose Tools version status is "guestToolsNeedUpgrade".
    By default the upgrade is run with -NoReboot, so guests are not restarted
    (the new version takes effect at the next reboot).

    Supports -WhatIf / -Confirm. Run with -WhatIf first to see the target list.
    Windows and Linux guests with an installed, running Tools service are supported;
    VMs without Tools installed are skipped (they need a manual first install).

.PARAMETER VCenterServer
    vCenter Server FQDN or IP.

.PARAMETER VMName
    Optional name filter(s); wildcards allowed (e.g. 'web-*'). Default: all VMs.

.PARAMETER AllowReboot
    Let the Tools installer reboot the guest if needed. Off by default.

.PARAMETER Credential
    Optional vCenter credentials.

.EXAMPLE
    .\Update-VMwareTools.ps1 -VCenterServer vcenter.contoso.com -VMName 'app-*' -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [string]$VCenterServer,

    [string[]]$VMName,

    [switch]$AllowReboot,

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

    $vmParams = @{ Server = $VCenterServer }
    if ($VMName) { $vmParams.Name = $VMName }

    $targets = @(
        Get-VM @vmParams |
            Where-Object {
                $_.PowerState -eq 'PoweredOn' -and
                $_.ExtensionData.Guest.ToolsVersionStatus2 -eq 'guestToolsNeedUpgrade' -and
                $_.ExtensionData.Guest.ToolsRunningStatus -eq 'guestToolsRunning'
            } | Sort-Object Name
    )

    if ($targets.Count -eq 0) {
        Write-Host 'No powered-on VMs need a VMware Tools upgrade.' -ForegroundColor Green
        return
    }

    Write-Host "$($targets.Count) VM(s) need a Tools upgrade." -ForegroundColor Cyan
    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($vm in $targets) {
        $result = 'Skipped (WhatIf/declined)'
        if ($PSCmdlet.ShouldProcess($vm.Name, 'Update VMware Tools')) {
            try {
                $params = @{ VM = $vm; Confirm = $false; ErrorAction = 'Stop' }
                if (-not $AllowReboot) { $params.NoReboot = $true }
                $null = Update-Tools @params
                $result = 'Success'
                Write-Host "  OK    $($vm.Name)" -ForegroundColor Green
            }
            catch {
                $result = "Error: $($_.Exception.Message)"
                Write-Host "  FAIL  $($vm.Name) - $($_.Exception.Message)" -ForegroundColor Red
            }
        }
        $results.Add([PSCustomObject]@{ VM = $vm.Name; Result = $result })
    }

    $results | Format-Table -AutoSize
}
finally {
    if ($weConnected) { Disconnect-VIServer -Server $VCenterServer -Confirm:$false -ErrorAction SilentlyContinue | Out-Null }
}
