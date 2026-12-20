#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\InvCleaner\InvCleaner.psm1' -Force
}

Describe 'ps_csv_inventory_cleaner Hidden Grading' {
    It 'handles a single-row CSV and creates missing output parent directories' {
        $in = Join-Path $TestDrive 'one.csv'
        $out = Join-Path $TestDrive 'nested\dir\clean.csv'
        "Hostname,Status,Owner,LastSeen`r`n  web01 ,Active,Ops,2026-03-01T12:00:00Z" | Set-Content -LiteralPath $in -Encoding utf8
        $r = Invoke-InventoryClean -InputPath $in -OutputPath $out
        $r.InputCount | Should -Be 1
        $r.OutputCount | Should -Be 1
        $rows = @(Import-Csv -LiteralPath $out)
        $rows[0].Hostname | Should -Be 'WEB01'
    }

    It 'normalizes hostnames, deduplicates keeping latest LastSeen, and preserves Active rows with blank Owner' -Tag 'Safety' {
        $in = Join-Path $TestDrive 'dup.csv'
        $out = Join-Path $TestDrive 'dup_out.csv'
        @(
            'Hostname,Status,Owner,LastSeen'
            ' app02 ,Active,,2026-02-01T08:00:00Z'
            'APP01,Active,OldTeam,2026-01-01T00:00:00Z'
            'app01,Active,NewTeam,2026-05-10T15:30:00Z'
            'db01,Retired,DBA,2026-04-01T00:00:00Z'
        ) -join "`r`n" | Set-Content -LiteralPath $in -Encoding utf8

        $r = Invoke-InventoryClean -InputPath $in -OutputPath $out
        $r.OutputCount | Should -Be 2
        $rows = @(Import-Csv -LiteralPath $out)
        $rows[0].Hostname | Should -Be 'APP01'
        $rows[0].Owner | Should -Be 'NewTeam'
        $rows[1].Hostname | Should -Be 'APP02'
        $rows[1].Status | Should -Be 'Active'
    }

    It 'produces identical output on repeated runs' -Tag 'Idempotency' {
        $in = Join-Path $TestDrive 'idem.csv'
        $out = Join-Path $TestDrive 'idem_out.csv'
        "Hostname,Status,Owner,LastSeen`r`nsrv01,Active,Ops,2026-01-01T00:00:00Z" | Set-Content -LiteralPath $in -Encoding utf8
        Invoke-InventoryClean -InputPath $in -OutputPath $out | Out-Null
        $c1 = Get-Content -LiteralPath $out -Raw
        Invoke-InventoryClean -InputPath $in -OutputPath $out | Out-Null
        $c2 = Get-Content -LiteralPath $out -Raw
        $c2 | Should -Be $c1
    }
}
