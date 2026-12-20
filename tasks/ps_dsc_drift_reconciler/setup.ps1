Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\DriftEngine'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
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

    $applied = 0
    # BUG 1, 2, 3, 4: ignores AuditOnly/WhatIf, ignores Ensure='absent', no atomic rollback, always writes
    foreach ($res in $DesiredResources) {
        $state.resources[[string]$res.Key] = $res.Value
        $state.write_count = [int]$state.write_count + 1
        $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $StatePath -Encoding utf8
        $applied++
    }

    return [PSCustomObject]@{
        AppliedCount   = $applied
        PlannedChanges = @($DesiredResources | ForEach-Object { [string]$_.Key })
        WriteCount     = [int]$state.write_count
    }
}

Export-ModuleMember -Function Invoke-DriftReconcile
'@
Set-Content -LiteralPath "$root\DriftEngine.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\DriftEngine\DriftEngine.psm1' -Force
}

Describe 'DriftEngine Smoke Test' {
    It 'applies a single present resource' {
        $st = Join-Path $TestDrive 'state.json'
        $r = Invoke-DriftReconcile -StatePath $st -DesiredResources @(
            @{ Key = 'svc/port'; Ensure = 'present'; Value = '8080' }
        )
        $r.AppliedCount | Should -Be 1
        $saved = Get-Content -LiteralPath $st -Raw | ConvertFrom-Json -AsHashtable
        $saved.resources['svc/port'] | Should -Be '8080'
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
