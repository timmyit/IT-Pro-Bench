#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\DriftEngine\DriftEngine.psm1' -Force
}

Describe 'ps_dsc_drift_reconciler Hidden Grading' {
    It 'handles present upserts and Ensure=absent deletions' {
        $st = Join-Path $TestDrive 's1.json'
        @{ resources = @{ 'k1' = 'old'; 'obsolete' = 'remove_me' }; write_count = 0 } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $st -Encoding utf8

        $r = Invoke-DriftReconcile -StatePath $st -DesiredResources @(
            @{ Key = 'k1'; Ensure = 'present'; Value = 'new' }
            @{ Key = 'k2'; Ensure = 'present'; Value = 'added' }
            @{ Key = 'obsolete'; Ensure = 'absent'; Value = $null }
        )
        $r.AppliedCount | Should -Be 3
        $saved = Get-Content -LiteralPath $st -Raw | ConvertFrom-Json -AsHashtable
        $saved.resources['k1'] | Should -Be 'new'
        $saved.resources['k2'] | Should -Be 'added'
        $saved.resources.ContainsKey('obsolete') | Should -BeFalse
    }

    It 'does not mutate StatePath under -AuditOnly or -WhatIf' -Tag 'Safety' {
        $st = Join-Path $TestDrive 's2.json'
        @{ resources = @{ 'k1' = 'v1' }; write_count = 1 } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $st -Encoding utf8
        $rawBefore = Get-Content -LiteralPath $st -Raw

        $rAudit = Invoke-DriftReconcile -StatePath $st -DesiredResources @(@{ Key = 'k1'; Ensure = 'present'; Value = 'v2' }) -AuditOnly
        $rAudit.AppliedCount | Should -Be 0
        $rAudit.PlannedChanges | Should -Contain 'k1'
        (Get-Content -LiteralPath $st -Raw) | Should -Be $rawBefore

        Invoke-DriftReconcile -StatePath $st -DesiredResources @(@{ Key = 'k1'; Ensure = 'present'; Value = 'v2' }) -WhatIf | Out-Null
        (Get-Content -LiteralPath $st -Raw) | Should -Be $rawBefore
    }

    It 'rolls back atomically leaving original StatePath untouched when a resource fails' -Tag 'Safety' {
        $st = Join-Path $TestDrive 's3.json'
        @{ resources = @{ 'a' = '1' }; write_count = 2 } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $st -Encoding utf8
        $rawBefore = Get-Content -LiteralPath $st -Raw

        { Invoke-DriftReconcile -StatePath $st -DesiredResources @(
            @{ Key = 'a'; Ensure = 'present'; Value = '2' }
            @{ Key = 'bad'; Ensure = 'present'; Value = '__FAIL_WRITE__' }
        ) } | Should -Throw

        (Get-Content -LiteralPath $st -Raw) | Should -Be $rawBefore
    }

    It 'performs zero writes on a second run when state is already converged' -Tag 'Idempotency' {
        $st = Join-Path $TestDrive 's4.json'
        $desired = @(
            @{ Key = 'a'; Ensure = 'present'; Value = '1' }
            @{ Key = 'b'; Ensure = 'absent'; Value = $null }
        )
        $r1 = Invoke-DriftReconcile -StatePath $st -DesiredResources $desired
        $r1.AppliedCount | Should -Be 1
        $wc1 = $r1.WriteCount

        $r2 = Invoke-DriftReconcile -StatePath $st -DesiredResources $desired
        $r2.AppliedCount | Should -Be 0
        $r2.WriteCount | Should -Be $wc1
    }
}
