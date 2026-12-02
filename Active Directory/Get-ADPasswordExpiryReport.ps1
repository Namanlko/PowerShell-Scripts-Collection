#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Reports enabled users whose password is expired or about to expire.

.DESCRIPTION
    Uses the computed attribute msDS-UserPasswordExpiryTimeComputed, so fine-grained
    password policies are honoured. Accounts with "Password never expires" are skipped.
    The CSV includes the user's email address so it can feed a notification process.

.PARAMETER DaysToWarn
    Report passwords that expire within this many days (or have already expired). Default 14.

.PARAMETER SearchBase
    Optional OU distinguished name to limit the search.

.PARAMETER Server
    Optional domain controller / domain to query.

.PARAMETER OutputCsvPath
    CSV output path. Defaults to a timestamped file in the current folder.

.EXAMPLE
    .\Get-ADPasswordExpiryReport.ps1 -DaysToWarn 7
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 365)]
    [int]$DaysToWarn = 14,

    [string]$SearchBase,

    [string]$Server,

    [string]$OutputCsvPath = ".\PasswordExpiry_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
)

$adParams = @{
    Filter      = 'Enabled -eq $true -and PasswordNeverExpires -eq $false'
    Properties  = 'DisplayName', 'Mail', 'PasswordLastSet', 'msDS-UserPasswordExpiryTimeComputed'
    ErrorAction = 'Stop'
}
if ($SearchBase) { $adParams.SearchBase = $SearchBase }
if ($Server)     { $adParams.Server     = $Server }

$now    = Get-Date
$cutoff = $now.AddDays($DaysToWarn)

$report = Get-ADUser @adParams | ForEach-Object {
    $raw = $_.'msDS-UserPasswordExpiryTimeComputed'
    # 0 or Int64.MaxValue means "no expiry / not set"
    if (-not $raw -or $raw -eq [Int64]::MaxValue) { return }

    $expires = [DateTime]::FromFileTime($raw)
    if ($expires -gt $cutoff) { return }

    [PSCustomObject]@{
        SamAccountName  = $_.SamAccountName
        DisplayName     = $_.DisplayName
        Mail            = $_.Mail
        PasswordLastSet = $_.PasswordLastSet
        ExpiryDate      = $expires
        DaysLeft        = [int][math]::Floor(($expires - $now).TotalDays)
        State           = if ($expires -lt $now) { 'Expired' } else { 'Expiring' }
    }
} | Sort-Object ExpiryDate

$count = @($report).Count
if ($count -eq 0) {
    Write-Host "No passwords expiring within $DaysToWarn day(s)." -ForegroundColor Green
    return
}

$report | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "$count account(s) exported to: $OutputCsvPath" -ForegroundColor Cyan
