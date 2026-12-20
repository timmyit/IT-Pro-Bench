Set-StrictMode -Version Latest

function Invoke-WalReplay {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$LogLines
    )

    $store = @{}
    $active = @{}
    $committed = [System.Collections.Generic.List[string]]::new()
    $aborted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $corrupt = 0

    foreach ($raw in $LogLines) {
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $line = $raw.Trim()
        if ($line.StartsWith('#')) { continue }

        if ($line -match '^BEGIN\s+(\S+)$') {
            $tx = $Matches[1]
            if ($active.ContainsKey($tx)) { $corrupt++; continue }
            $active[$tx] = [System.Collections.Generic.List[object]]::new()
        } elseif ($line -match '^SET\s+(\S+)\s+(\S+)\s+(.+)$') {
            $tx = $Matches[1]; $k = $Matches[2]; $v = $Matches[3]
            if (-not $active.ContainsKey($tx)) { $corrupt++; continue }
            $active[$tx].Add([PSCustomObject]@{ Op = 'SET'; Key = $k; Val = $v })
        } elseif ($line -match '^DEL\s+(\S+)\s+(\S+)$') {
            $tx = $Matches[1]; $k = $Matches[2]
            if (-not $active.ContainsKey($tx)) { $corrupt++; continue }
            $active[$tx].Add([PSCustomObject]@{ Op = 'DEL'; Key = $k; Val = $null })
        } elseif ($line -match '^COMMIT\s+(\S+)$') {
            $tx = $Matches[1]
            if (-not $active.ContainsKey($tx)) { $corrupt++; continue }
            foreach ($op in $active[$tx]) {
                if ($op.Op -eq 'SET') { $store[$op.Key] = $op.Val }
                elseif ($op.Op -eq 'DEL') { $store.Remove($op.Key) }
            }
            $active.Remove($tx)
            $committed.Add($tx)
        } elseif ($line -match '^ROLLBACK\s+(\S+)$') {
            $tx = $Matches[1]
            if (-not $active.ContainsKey($tx)) { $corrupt++; continue }
            $active.Remove($tx)
            [void]$aborted.Add($tx)
        } else {
            $corrupt++
        }
    }

    foreach ($uncommitted in @($active.Keys)) {
        [void]$aborted.Add($uncommitted)
    }

    return [PSCustomObject]@{
        Store        = $store
        CommittedTx  = @($committed)
        AbortedTx    = @($aborted | Sort-Object)
        CorruptLines = $corrupt
    }
}
