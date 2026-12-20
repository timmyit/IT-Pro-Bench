Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\InvCleaner'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-InventoryClean {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InputPath,
        [Parameter(Mandatory)][string]$OutputPath
    )

    $rows = Import-Csv -LiteralPath $InputPath
    # BUG 1: crashes on single-row CSV under StrictMode
    $inCount = $rows.Count

    # BUG 2 & 4: no trimming/uppercasing/dedup, and drops rows with blank Owner
    $kept = @($rows | Where-Object { $_.Owner })

    # BUG 3: does not create missing parent directory
    $kept | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding utf8

    return [PSCustomObject]@{
        InputCount  = $inCount
        OutputCount = $kept.Count
    }
}

Export-ModuleMember -Function Invoke-InventoryClean
'@
Set-Content -LiteralPath "$root\InvCleaner.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\InvCleaner\InvCleaner.psm1' -Force
}

Describe 'InvCleaner Smoke Test' {
    It 'exports a clean 2-row CSV' {
        $in = Join-Path $TestDrive 'in.csv'
        $out = Join-Path $TestDrive 'out.csv'
        "Hostname,Status,Owner,LastSeen`r`nSRV01,Active,Ops,2026-01-01T10:00:00Z`r`nSRV02,Active,Net,2026-01-02T10:00:00Z" | Set-Content $in -Encoding utf8
        $r = Invoke-InventoryClean -InputPath $in -OutputPath $out
        $r.OutputCount | Should -Be 2
        Test-Path $out | Should -BeTrue
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
