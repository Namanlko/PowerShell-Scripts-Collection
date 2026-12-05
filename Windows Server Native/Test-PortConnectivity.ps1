<#
.SYNOPSIS
    Tests TCP connectivity to one or more hosts and ports, with a real timeout.

.DESCRIPTION
    A lightweight, cross-version replacement for Test-NetConnection (which is
    slow when a port is filtered and absent on some builds). Each connection
    attempt is bounded by -TimeoutMs. Useful for validating firewall rules,
    e.g. before/after a change.

.PARAMETER ComputerName
    Hostnames or IPs to test.

.PARAMETER Port
    TCP ports to test on each host.

.PARAMETER TimeoutMs
    Per-connection timeout in milliseconds. Default 3000.

.PARAMETER OutputCsvPath
    Optional CSV output path.

.EXAMPLE
    .\Test-PortConnectivity.ps1 -ComputerName dc01,dc02 -Port 389,636,3268,88,445
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, ValueFromPipeline)]
    [string[]]$ComputerName,

    [Parameter(Mandatory)]
    [ValidateRange(1, 65535)]
    [int[]]$Port,

    [ValidateRange(100, 60000)]
    [int]$TimeoutMs = 3000,

    [string]$OutputCsvPath
)

begin {
    $results = [System.Collections.Generic.List[object]]::new()
}

process {
    foreach ($target in $ComputerName) {
        foreach ($p in $Port) {
            $client = [System.Net.Sockets.TcpClient]::new()
            $sw     = [System.Diagnostics.Stopwatch]::StartNew()
            $state  = 'Closed/Filtered'
            $detail = $null
            try {
                $task = $client.ConnectAsync($target, $p)
                if ($task.Wait($TimeoutMs)) {
                    $state = if ($client.Connected) { 'Open' } else { 'Closed/Filtered' }
                }
                else {
                    $state = 'Timeout'
                }
            }
            catch {
                $inner  = if ($_.Exception.InnerException) { $_.Exception.InnerException } else { $_.Exception }
                $detail = $inner.Message
                $state  = if ($inner -is [System.Net.Sockets.SocketException] -and $inner.SocketErrorCode -eq 'HostNotFound') { 'DNS Failure' } else { 'Closed/Filtered' }
            }
            finally {
                $sw.Stop()
                $client.Dispose()
            }

            $row = [PSCustomObject]@{
                ComputerName = $target
                Port         = $p
                State        = $state
                ElapsedMs    = [int]$sw.ElapsedMilliseconds
                Detail       = $detail
            }
            $results.Add($row)
            $color = if ($state -eq 'Open') { 'Green' } else { 'Yellow' }
            Write-Host ("{0,-30} {1,-6} {2}" -f $target, $p, $state) -ForegroundColor $color
        }
    }
}

end {
    if ($OutputCsvPath) {
        $results | Export-Csv -Path $OutputCsvPath -NoTypeInformation -Encoding UTF8
        Write-Host "Results saved to: $OutputCsvPath" -ForegroundColor Cyan
    }
    else {
        $results
    }
}
