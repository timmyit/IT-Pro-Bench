Set-StrictMode -Version Latest

function Resolve-GpoEffectivePolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Links,
        [Parameter(Mandatory)][string]$TargetPath,
        [string[]]$BlockedScopes = @()
    )

    $targetNorm = $TargetPath.Trim().TrimEnd('/')
    $targetSegs = @($targetNorm -split '/')

    # Build set of valid prefix scopes and their depth (1..N)
    $scopeDepth = @{}
    $prefix = ''
    for ($i = 0; $i -lt $targetSegs.Count; $i++) {
        $prefix = if ($i -eq 0) { $targetSegs[$i] } else { "$prefix/$($targetSegs[$i])" }
        $scopeDepth[$prefix] = $i + 1
    }

    # Find deepest (narrowest) blocked scope along TargetPath
    $minNormalDepth = 1
    foreach ($bs in @($BlockedScopes)) {
        if ([string]::IsNullOrWhiteSpace($bs)) { continue }
        $bn = $bs.Trim().TrimEnd('/')
        if ($scopeDepth.ContainsKey($bn) -and $scopeDepth[$bn] -gt $minNormalDepth) {
            $minNormalDepth = $scopeDepth[$bn]
        }
    }

    $applicable = [System.Collections.Generic.List[object]]::new()
    foreach ($l in $Links) {
        if (-not [bool]$l.Enabled) { continue }
        $sn = ([string]$l.Scope).Trim().TrimEnd('/')
        if (-not $scopeDepth.ContainsKey($sn)) { continue }
        $applicable.Add([PSCustomObject]@{
            Depth    = $scopeDepth[$sn]
            Order    = [int]$l.Order
            Enforced = [bool]$l.Enforced
            GpoName  = [string]$l.GpoName
            Settings = $l.Settings
        })
    }

    $effective = @{}
    $winners = @{}

    # 1. Apply non-Enforced links from broadest (depth >= minNormalDepth) to narrowest, high Order -> low Order
    $normal = @($applicable | Where-Object { -not $_.Enforced -and $_.Depth -ge $minNormalDepth } |
        Sort-Object @{ Expression = 'Depth'; Ascending = $true }, @{ Expression = 'Order'; Descending = $true })
    foreach ($n in $normal) {
        foreach ($k in $n.Settings.Keys) {
            $effective[$k] = $n.Settings[$k]
            $winners[$k] = $n.GpoName
        }
    }

    # 2. Apply Enforced links LAST: narrowest -> broadest, high Order -> low Order (so broadest + lowest Order wins!)
    $enforced = @($applicable | Where-Object { $_.Enforced } |
        Sort-Object @{ Expression = 'Depth'; Descending = $true }, @{ Expression = 'Order'; Descending = $true })
    foreach ($e in $enforced) {
        foreach ($k in $e.Settings.Keys) {
            $effective[$k] = $e.Settings[$k]
            $winners[$k] = $e.GpoName
        }
    }

    return [PSCustomObject]@{
        EffectiveSettings = $effective
        WinningGpo        = $winners
    }
}
