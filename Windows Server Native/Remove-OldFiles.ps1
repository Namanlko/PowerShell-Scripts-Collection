<#
.SYNOPSIS
    Deletes files older than N days from one or more folders (log / temp clean-up).

.DESCRIPTION
    Safe-by-design clean-up helper:
      * Supports -WhatIf / -Confirm. ALWAYS dry-run first.
      * Refuses to run on drive roots and core system folders.
      * Only touches files (never recurses into reparse points/junctions).
      * Optionally removes folders left empty.
      * Prints a summary of files removed and space reclaimed.

.PARAMETER Path
    One or more folders to clean.

.PARAMETER OlderThanDays
    Delete files whose LastWriteTime is older than this. Default 30.

.PARAMETER Filter
    File name filter, e.g. '*.log'. Default '*' (all files).

.PARAMETER Recurse
    Include sub-folders.

.PARAMETER RemoveEmptyFolders
    With -Recurse, delete sub-folders that end up empty.

.EXAMPLE
    .\Remove-OldFiles.ps1 -Path D:\Logs\App -OlderThanDays 14 -Filter *.log -Recurse -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [string[]]$Path,

    [ValidateRange(0, 3650)]
    [int]$OlderThanDays = 30,

    [string]$Filter = '*',

    [switch]$Recurse,

    [switch]$RemoveEmptyFolders
)

$protected = @(
    $env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData,
    (Join-Path $env:SystemDrive 'Users'), $env:USERPROFILE
) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }

$cutoff     = (Get-Date).AddDays(-$OlderThanDays)
$totalFiles = 0
$totalBytes = [int64]0
$failed     = 0

foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p -PathType Container)) {
        Write-Warning "Folder not found, skipping: $p"
        continue
    }

    $full = (Resolve-Path -LiteralPath $p).ProviderPath.TrimEnd('\')

    if ($full -match '^[A-Za-z]:$' -or $full -in $protected) {
        Write-Warning "Refusing to clean protected location: $full"
        continue
    }

    Write-Host "Scanning $full (older than $OlderThanDays day(s), filter '$Filter')..." -ForegroundColor Cyan

    $gci = @{ LiteralPath = $full; Filter = $Filter; File = $true; Force = $true; ErrorAction = 'SilentlyContinue' }
    if ($Recurse) { $gci.Recurse = $true }

    $old = Get-ChildItem @gci | Where-Object {
        $_.LastWriteTime -lt $cutoff -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
    }

    foreach ($f in $old) {
        if ($PSCmdlet.ShouldProcess($f.FullName, 'Delete')) {
            try {
                $size = $f.Length
                Remove-Item -LiteralPath $f.FullName -Force -Confirm:$false -ErrorAction Stop
                $totalFiles++
                $totalBytes += $size
            }
            catch {
                $failed++
                Write-Verbose "Could not delete $($f.FullName): $($_.Exception.Message)"
            }
        }
        else {
            $totalFiles++
            $totalBytes += $f.Length    # counted as "would delete" under -WhatIf
        }
    }

    if ($Recurse -and $RemoveEmptyFolders) {
        Get-ChildItem -LiteralPath $full -Directory -Recurse -Force -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Length } -Descending |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            ForEach-Object {
                if (-not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue)) {
                    if ($PSCmdlet.ShouldProcess($_.FullName, 'Remove empty folder')) {
                        Remove-Item -LiteralPath $_.FullName -Force -Confirm:$false -ErrorAction SilentlyContinue
                    }
                }
            }
    }
}

$mb   = [math]::Round($totalBytes / 1MB, 1)
$verb = if ($WhatIfPreference) { 'would be removed' } else { 'removed' }
Write-Host "$totalFiles file(s) $verb, $mb MB. $failed file(s) could not be deleted (in use or no permission)." -ForegroundColor Green
