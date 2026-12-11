<#
.SYNOPSIS
    Check, start, stop or restart Windows services on one or more servers.

.DESCRIPTION
    Works the same on Windows PowerShell 5.1 and PowerShell 7 by running the
    service operation through Invoke-Command on remote machines (or directly on
    the local one). Service names accept wildcards. Each action is confirmed with
    the final state, and the run produces one result row per service.

    Status is read-only. Start / Stop / Restart support -WhatIf / -Confirm.

.PARAMETER ComputerName
    Target servers. Default: local computer.

.PARAMETER ServiceName
    One or more service names (short names, wildcards allowed), e.g. 'Spooler','W3SVC','MSSQL*'.

.PARAMETER Action
    Status | Start | Stop | Restart. Default Status.

.PARAMETER Credential
    Optional alternate credentials for remote servers.

.PARAMETER OutputCsvPath
    Optional CSV output path.

.EXAMPLE
    .\Invoke-ServiceAction.ps1 -ComputerName app01,app02 -ServiceName Spooler -Action Status

.EXAMPLE
    .\Invoke-ServiceAction.ps1 -ComputerName app01 -ServiceName W3SVC -Action Restart -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string[]]$ComputerName = $env:COMPUTERNAME,

    [Parameter(Mandatory)]
    [string[]]$ServiceName,

    [ValidateSet('Status', 'Start', 'Stop', 'Restart')]
    [string]$Action = 'Status',

    [System.Management.Automation.PSCredential]$Credential,

    [string]$OutputCsvPath
)

$worker = {
    param([string[]]$Names, [string]$Action, [bool]$Execute)

    foreach ($pattern in $Names) {
        $services = @(Get-Service -Name $pattern -ErrorAction SilentlyContinue)
        if ($services.Count -eq 0) {
            [PSCustomObject]@{ Service = $pattern; DisplayName = $null; Before = $null; After = $null; Result = 'Not found' }
            continue
        }

        foreach ($svc in $services) {
            $before = $svc.Status.ToString()
            $result = 'OK'
            try {
                if ($Execute) {
                    switch ($Action) {
                        'Start'   { if ($svc.Status -ne 'Running') { Start-Service -InputObject $svc -Confirm:$false -ErrorAction Stop } else { $result = 'Already running' } }
                        'Stop'    { if ($svc.Status -ne 'Stopped') { Stop-Service  -InputObject $svc -Force -Confirm:$false -ErrorAction Stop } else { $result = 'Already stopped' } }
                        'Restart' { Restart-Service -InputObject $svc -Force -Confirm:$false -ErrorAction Stop }
                    }
                    $svc.Refresh()
                }
                elseif ($Action -ne 'Status') { $result = 'Skipped (WhatIf/declined)' }
            }
            catch { $result = "Error: $($_.Exception.Message)" }

            [PSCustomObject]@{
                Service     = $svc.Name
                DisplayName = $svc.DisplayName
                Before      = $before
                After       = $svc.Status.ToString()
                Result      = $result
            }
        }
    }
}

$results = foreach ($server in ($ComputerName | Where-Object { $_ } | Select-Object -Unique)) {
    $isLocal = $server -in @('.', 'localhost', $env:COMPUTERNAME)
    $execute = $true

    if ($Action -ne 'Status') {
        $execute = $PSCmdlet.ShouldProcess("$server ($($ServiceName -join ', '))", "$Action service(s)")
    }

    try {
        if ($isLocal) {
            $rows = & $worker $ServiceName $Action $execute
        }
        else {
            $ic = @{ ComputerName = $server; ScriptBlock = $worker; ArgumentList = @($ServiceName, $Action, $execute); ErrorAction = 'Stop' }
            if ($Credential) { $ic.Credential = $Credential }
            $rows = Invoke-Command @ic
        }
        $rows | ForEach-Object {
            [PSCustomObject]@{
                ComputerName = $server
                Service      = $_.Service
                DisplayName  = $_.DisplayName
                Before       = $_.Before
                After        = $_.After
                Result       = $_.Result
            }
        }
    }
    catch {
        [PSCustomObject]@{
            ComputerName = $server; Service = ($ServiceName -join ','); DisplayName = $null
            Before = $null; After = $null; Result = "Error: $($_.Exception.Message)"
        }
    }
}

$results | Format-Table -AutoSize
if ($OutputCsvPath) {
    $results | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "Results saved to: $OutputCsvPath" -ForegroundColor Cyan
}
