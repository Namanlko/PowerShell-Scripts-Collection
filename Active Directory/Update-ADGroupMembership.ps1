#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Bulk add or remove users from AD groups using a CSV file.

.DESCRIPTION
    CSV columns (header row required):
        SamAccountName,GroupName,Action
    Action is Add or Remove. The script is idempotent: adding an existing member or
    removing a non-member is reported as "Skipped", not an error.

    Supports -WhatIf / -Confirm, so always do a dry run first:
        .\Update-ADGroupMembership.ps1 -CsvPath .\changes.csv -WhatIf

    A result CSV is written so every change is auditable.

.PARAMETER CsvPath
    Input CSV file.

.PARAMETER ResultCsvPath
    Result log path. Defaults to a timestamped file in the current folder.

.PARAMETER Server
    Optional domain controller to target (recommended so all changes hit one DC).

.PARAMETER Credential
    Optional alternate credentials.

.EXAMPLE
    .\Update-ADGroupMembership.ps1 -CsvPath .\changes.csv -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [string]$CsvPath,

    [string]$ResultCsvPath = ".\GroupMembershipResult_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv",

    [string]$Server,

    [System.Management.Automation.PSCredential]$Credential
)

if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) {
    Write-Error "CSV not found: $CsvPath"
    return
}

$rowsIn = @(Import-Csv -LiteralPath $CsvPath)
$missing = 'SamAccountName', 'GroupName', 'Action' | Where-Object { $_ -notin $rowsIn[0].PSObject.Properties.Name }
if ($rowsIn.Count -eq 0 -or $missing) {
    Write-Error "CSV is empty or missing required column(s): $($missing -join ', ')"
    return
}

$common = @{ ErrorAction = 'Stop' }
if ($Server)     { $common.Server     = $Server }
if ($Credential) { $common.Credential = $Credential }

$log     = [System.Collections.Generic.List[object]]::new()
$members = @{}     # cache: group -> HashSet of member DNs (so we query each group once)

function Add-Log {
    param($Row, [string]$Result, [string]$Detail)
    $log.Add([PSCustomObject]@{
        Timestamp      = Get-Date -Format 's'
        SamAccountName = $Row.SamAccountName
        GroupName      = $Row.GroupName
        Action         = $Row.Action
        Result         = $Result
        Detail         = $Detail
    })
    $color = switch ($Result) { 'Success' { 'Green' } 'Skipped' { 'Gray' } 'WhatIf' { 'Cyan' } default { 'Red' } }
    Write-Host ("{0,-8} {1} / {2} / {3} {4}" -f $Result, $Row.Action, $Row.GroupName, $Row.SamAccountName, $Detail) -ForegroundColor $color
}

foreach ($row in $rowsIn) {
    $sam    = "$($row.SamAccountName)".Trim()
    $group  = "$($row.GroupName)".Trim()
    $action = "$($row.Action)".Trim()

    if (-not $sam -or -not $group) { Add-Log $row 'Error' 'Blank SamAccountName or GroupName'; continue }
    if ($action -notin 'Add', 'Remove') { Add-Log $row 'Error' "Unknown action '$action' (use Add or Remove)"; continue }

    try {
        $user = Get-ADUser -Identity $sam @common

        if (-not $members.ContainsKey($group)) {
            $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($m in (Get-ADGroupMember -Identity $group @common)) { [void]$set.Add($m.distinguishedName) }
            $members[$group] = $set
        }
        $isMember = $members[$group].Contains($user.DistinguishedName)

        if ($action -eq 'Add') {
            if ($isMember) { Add-Log $row 'Skipped' 'already a member'; continue }
            if ($PSCmdlet.ShouldProcess("$group", "Add $sam")) {
                Add-ADGroupMember -Identity $group -Members $user -Confirm:$false @common
                [void]$members[$group].Add($user.DistinguishedName)
                Add-Log $row 'Success' ''
            }
            else { Add-Log $row 'WhatIf' '' }
        }
        else {
            if (-not $isMember) { Add-Log $row 'Skipped' 'not a member'; continue }
            if ($PSCmdlet.ShouldProcess("$group", "Remove $sam")) {
                Remove-ADGroupMember -Identity $group -Members $user -Confirm:$false @common
                [void]$members[$group].Remove($user.DistinguishedName)
                Add-Log $row 'Success' ''
            }
            else { Add-Log $row 'WhatIf' '' }
        }
    }
    catch {
        Add-Log $row 'Error' $_.Exception.Message
    }
}

$log | Export-Csv -Path $ResultCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "`nResult log saved to: $ResultCsvPath" -ForegroundColor Cyan
