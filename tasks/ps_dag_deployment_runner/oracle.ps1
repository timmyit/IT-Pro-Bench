Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-DagDeployment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Steps,
        [Parameter(Mandatory)][string]$StatePath
    )

    $byId = @{}
    foreach ($s in $Steps) {
        $id = [string]$s.Id
        if ($byId.ContainsKey($id)) { throw "Duplicate step id '$id'." }
        $byId[$id] = $s
    }

    # Validate dependencies and compute in-degree / adjacency for Kahn topological sort
    $inDegree = @{}
    $children = @{}
    foreach ($id in $byId.Keys) {
        $inDegree[$id] = 0
        $children[$id] = [System.Collections.Generic.List[string]]::new()
    }
    foreach ($id in $byId.Keys) {
        $deps = @(if ($byId[$id].DependsOn) { $byId[$id].DependsOn })
        foreach ($d in $deps) {
            $dId = [string]$d
            if (-not $byId.ContainsKey($dId)) {
                throw "Step '$id' depends on unknown step '$dId'."
            }
            $children[$dId].Add($id)
            $inDegree[$id]++
        }
    }

    $ordered = [System.Collections.Generic.List[string]]::new()
    $ready = [System.Collections.Generic.List[string]]::new()
    foreach ($id in ($inDegree.Keys | Sort-Object)) {
        if ($inDegree[$id] -eq 0) { $ready.Add($id) }
    }

    while ($ready.Count -gt 0) {
        $sortedReady = @($ready | Sort-Object)
        $cur = $sortedReady[0]
        [void]$ready.Remove($cur)
        $ordered.Add($cur)
        foreach ($ch in $children[$cur]) {
            $inDegree[$ch]--
            if ($inDegree[$ch] -eq 0) { $ready.Add($ch) }
        }
    }

    if ($ordered.Count -ne $byId.Count) {
        throw 'Circular dependency detected in deployment DAG.'
    }

    $completed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if (Test-Path -LiteralPath $StatePath) {
        $st = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
        if ($st -and $st.PSObject.Properties['completed']) {
            foreach ($cid in @($st.completed)) { if ($cid) { [void]$completed.Add([string]$cid) } }
        }
    }

    $executed = [System.Collections.Generic.List[string]]::new()
    $skipped = [System.Collections.Generic.List[string]]::new()
    $rolledBack = [System.Collections.Generic.List[string]]::new()
    $failedStep = $null

    foreach ($id in $ordered) {
        if ($completed.Contains($id)) {
            $skipped.Add($id)
            continue
        }
        $step = $byId[$id]
        try {
            & $step.Action
            $executed.Add($id)
        } catch {
            $failedStep = $id
            for ($i = $executed.Count - 1; $i -ge 0; $i--) {
                $rbId = $executed[$i]
                $rbStep = $byId[$rbId]
                if ($rbStep.Rollback) { & $rbStep.Rollback }
                $rolledBack.Add($rbId)
            }
            return [PSCustomObject]@{
                Success    = $false
                Executed   = @($executed)
                Skipped    = @($skipped)
                RolledBack = @($rolledBack)
                FailedStep = $failedStep
            }
        }
    }

    foreach ($id in $executed) { [void]$completed.Add($id) }
    $stDir = Split-Path -Parent $StatePath
    if ($stDir -and -not (Test-Path -LiteralPath $stDir)) { New-Item -ItemType Directory -Force -Path $stDir | Out-Null }
    @{ completed = @($completed | Sort-Object) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StatePath -Encoding utf8

    return [PSCustomObject]@{
        Success    = $true
        Executed   = @($executed)
        Skipped    = @($skipped)
        RolledBack = @()
        FailedStep = $null
    }
}

Export-ModuleMember -Function Invoke-DagDeployment
'@
Set-Content -LiteralPath 'C:\work\DagDeploy\DagDeploy.psm1' -Value $fixed -Encoding utf8
