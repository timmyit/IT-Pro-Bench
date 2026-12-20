Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\HealthReport'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Export-ServiceHealthReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InputJsonPath,
        [Parameter(Mandatory)][string]$OutputJsonPath
    )

    $snap = Get-Content -LiteralPath $InputJsonPath -Raw | ConvertFrom-Json
    # BUG 1: crashes on empty/single service under StrictMode
    $svcs = $snap.services
    $total = $svcs.Count
    # BUG 2: case-sensitive -ceq
    $healthy = @($svcs | Where-Object { $_.status -ceq 'Running' })
    $unhealthy = @($svcs | Where-Object { $_.status -cne 'Running' })

    $report = [ordered]@{
        total           = $total
        healthy_count   = $healthy.Count
        unhealthy_count = $unhealthy.Count
        # BUG 4: unsorted
        unhealthy_names = @($unhealthy | ForEach-Object { $_.name })
        details         = $svcs
    }
    # BUG 3: default ConvertTo-Json depth truncates nested checks
    $report | ConvertTo-Json | Set-Content -LiteralPath $OutputJsonPath -Encoding utf8
    return [PSCustomObject]$report
}

Export-ModuleMember -Function Export-ServiceHealthReport
'@
Set-Content -LiteralPath "$root\HealthReport.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\HealthReport\HealthReport.psm1' -Force
}

Describe 'HealthReport Smoke Test' {
    It 'summarizes a 2-service snapshot' {
        $in = Join-Path $TestDrive 'snap.json'
        $out = Join-Path $TestDrive 'rep.json'
        @{ services = @(@{ name = 'A'; status = 'Running' }, @{ name = 'B'; status = 'Stopped' }) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $in -Encoding utf8
        $r = Export-ServiceHealthReport -InputJsonPath $in -OutputJsonPath $out
        $r.total | Should -Be 2
        $r.healthy_count | Should -Be 1
        $r.unhealthy_count | Should -Be 1
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
