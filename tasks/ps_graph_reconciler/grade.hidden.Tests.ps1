#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\GraphReconciler\MockGraph.psm1' -Force
    Import-Module 'C:\work\GraphReconciler\GraphReconciler.psm1' -Force
}

Describe 'ps_graph_reconciler Hidden Grading' {
    It 'follows @odata.nextLink across multiple pages' {
        $init = @(1..5 | ForEach-Object { [PSCustomObject]@{ id = "p$_"; name = "Pol $_" } })
        $srv = Start-MockGraphServer -InitialPolicies $init -PageSize 2
        try {
            $got = @(Get-GraphPolicies -BaseUrl $srv.BaseUrl -AccessToken 'tok_1')
            $got.Count | Should -Be 5
        } finally {
            Stop-MockGraphServer -Server $srv
        }
    }

    It 'retries HTTP 429 honoring Retry-After and refreshes token once on HTTP 401' {
        $init = @([PSCustomObject]@{ id = 'p1'; name = 'One' })
        $srv = Start-MockGraphServer -InitialPolicies $init -PageSize 5 -Fail429Count 2 -RequireTokenRefresh
        try {
            $got = @(Get-GraphPolicies -BaseUrl $srv.BaseUrl -AccessToken 'stale_tok')
            $got.Count | Should -Be 1
            $srv.State.token_refreshes | Should -Be 1
            $srv.State.rem_429 | Should -Be 0
        } finally {
            Stop-MockGraphServer -Server $srv
        }
    }

    It 'chunks $batch requests into at most 20 items and preserves deeply nested JSON (more than 2 levels)' {
        $srv = Start-MockGraphServer -InitialPolicies @() -PageSize 10
        try {
            $desired = @(1..25 | ForEach-Object {
                @{
                    id       = "pol-$_"
                    name     = "Policy $_"
                    settings = @{
                        level1 = @{
                            level2 = @{
                                enforce = $true
                                code    = "C$_"
                            }
                        }
                    }
                }
            })
            $res = Invoke-GraphPolicyReconcile -BaseUrl $srv.BaseUrl -AccessToken 'tok_1' -DesiredPolicies $desired
            $res.AppliedCount | Should -Be 25
            $srv.State.batch_sizes.Count | Should -Be 2
            ($srv.State.batch_sizes | Measure-Object -Maximum).Maximum | Should -BeLessOrEqual 20
            $p1 = $srv.State.policies | Where-Object { $_.id -eq 'pol-1' } | Select-Object -First 1
            $p1.settings.level1.level2.code | Should -Be 'C1'
        } finally {
            Stop-MockGraphServer -Server $srv
        }
    }

    It 'performs zero write operations on a second run with unchanged desired policies' -Tag 'Idempotency' {
        $srv = Start-MockGraphServer -InitialPolicies @() -PageSize 5
        try {
            $desired = @(
                @{ id = 'p1'; name = 'A'; settings = @{ nested = @{ enabled = $true } } }
                @{ id = 'p2'; name = 'B'; settings = @{ nested = @{ enabled = $false } } }
            )
            Invoke-GraphPolicyReconcile -BaseUrl $srv.BaseUrl -AccessToken 'tok_1' -DesiredPolicies $desired | Out-Null
            $writes1 = $srv.State.write_ops
            $writes1 | Should -Be 2

            $res2 = Invoke-GraphPolicyReconcile -BaseUrl $srv.BaseUrl -AccessToken 'tok_1' -DesiredPolicies $desired
            $res2.AppliedCount | Should -Be 0
            $srv.State.write_ops | Should -Be $writes1
        } finally {
            Stop-MockGraphServer -Server $srv
        }
    }
}
