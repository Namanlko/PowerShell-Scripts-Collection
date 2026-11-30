#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Lists locked-out AD users, with an optional unlock.

.DESCRIPTION
    Finds currently locked-out user accounts and shows when they were locked and
    which DC is the PDC emulator (where lockouts are authoritative - check its
    Security log, event 4740, to find the source machine).

    -Unlock unlocks the accounts it finds and supports -WhatIf / -Confirm.

.PARAMETER SearchBase
    Optional OU distinguished name to limit the search.

.PARAMETER Unlock
    Unlock every account found (prompts unless -Confirm:$false).

.PARAMETER Server
    Optional domain controller / domain to query.

.EXAMPLE
    .\Get-ADLockedOutUsers.ps1

.EXAMPLE
    .\Get-ADLockedOutUsers.ps1 -Unlock -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$SearchBase,
    [switch]$Unlock,
    [string]$Server
)

$common = @{ ErrorAction = 'Stop' }
if ($Server) { $common.Server = $Server }

$searchParams = @{ LockedOut = $true; UsersOnly = $true } + $common
if ($SearchBase) { $searchParams.SearchBase = $SearchBase }

$locked = @(Search-ADAccount @searchParams)

if ($locked.Count -eq 0) {
    Write-Host 'No locked-out accounts.' -ForegroundColor Green
    return
}

$pdc = try { (Get-ADDomain @common).PDCEmulator } catch { 'unknown' }

$report = foreach ($acct in $locked) {
    $u = Get-ADUser -Identity $acct.DistinguishedName -Properties LockoutTime, BadLogonCount, Mail @common
    $lockTime = if ($u.LockoutTime) { [DateTime]::FromFileTime($u.LockoutTime) } else { $null }

    $result = ''
    if ($Unlock) {
        if ($PSCmdlet.ShouldProcess($u.SamAccountName, 'Unlock account')) {
            try { Unlock-ADAccount -Identity $u.DistinguishedName -Confirm:$false @common; $result = 'Unlocked' }
            catch { $result = "Error: $($_.Exception.Message)" }
        }
        else { $result = 'WhatIf' }
    }

    [PSCustomObject]@{
        SamAccountName = $u.SamAccountName
        Name           = $u.Name
        Mail           = $u.Mail
        LockoutTime    = $lockTime
        BadLogonCount  = $u.BadLogonCount
        Result         = $result
    }
}

$report | Sort-Object LockoutTime -Descending | Format-Table -AutoSize
Write-Host "PDC emulator (check Security event 4740 here for the lockout source): $pdc" -ForegroundColor Cyan
