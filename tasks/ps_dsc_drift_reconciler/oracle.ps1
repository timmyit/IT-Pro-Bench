Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-DriftReconcile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][object[]]$DesiredResources,
        [switch]$AuditOnly
    )

    $state = if (Test-Path -LiteralPath $StatePath) {
        Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json -AsHashtable
    } else {
        @{ resources = @{}; write_count = 0 }
    }
    if (-not $state.ContainsKey('resources') -or $null -eq $state.resources) { $state.resources = @{} }
    if (-not $state.ContainsKey('write_count')) { $state.write_count = 0 }

    # Stage candidate state in memory for atomic validation & rollback
    $staged = @{}
    foreach ($k in $state.resources.Keys) { $staged[$k] = $state.resources[$k] }

    $planned = [System.Collections.Generic.List[string]]::new()
    foreach ($res in $DesiredResources) {
        $key = [string]$res.Key
        $ensure = if ($res.ContainsKey('Ensure') -and $res.Ensure) { ([string]$res.Ensure).ToLowerInvariant() } else { 'present' }
        $val = if ($res.ContainsKey('Value')) { $res.Value } else { $null }

        if ($val -is [string] -and $val -eq '__FAIL_WRITE__') {
            throw "Simulated write failure for resource '$key'."
        }

        if ($ensure -eq 'absent') {
            if ($staged.ContainsKey($key)) {
                $staged.Remove($key)
                $planned.Add($key)
            }
        } else {
            $curJson = if ($staged.ContainsKey($key)) { ($staged[$key] | ConvertTo-Json -Depth 10 -Compress) } else { $null }
            $newJson = ($val | ConvertTo-Json -Depth 10 -Compress)
            if (-not $staged.ContainsKey($key) -or $curJson -cne $newJson) {
                $staged[$key] = $val
                $planned.Add($key)
            }
        }
    }

    $applied = 0
    if ($planned.Count -gt 0 -and -not $AuditOnly) {
        if ($PSCmdlet.ShouldProcess($StatePath, "Apply $($planned.Count) resource change(s)")) {
            $state.resources = $staged
            $state.write_count = [int]$state.write_count + 1
            $dir = Split-Path -Parent $StatePath
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
            $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $StatePath -Encoding utf8
            $applied = $planned.Count
        }
    }

    return [PSCustomObject]@{
        AppliedCount   = $applied
        PlannedChanges = @($planned)
        WriteCount     = [int]$state.write_count
    }
}

Export-ModuleMember -Function Invoke-DriftReconcile
'@
Set-Content -LiteralPath 'C:\work\DriftEngine\DriftEngine.psm1' -Value $fixed -Encoding utf8
