#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\HealthReport\HealthReport.psm1' -Force
}

Describe 'ps_service_health_report Hidden Grading' {
    It 'handles 0-service and 1-service snapshots without StrictMode errors' {
        $in0 = Join-Path $TestDrive 's0.json'; $out0 = Join-Path $TestDrive 'r0.json'
        '{"services":[]}' | Set-Content -LiteralPath $in0 -Encoding utf8
        $r0 = Export-ServiceHealthReport -InputJsonPath $in0 -OutputJsonPath $out0
        $r0.total | Should -Be 0
        $r0.healthy_count | Should -Be 0

        $in1 = Join-Path $TestDrive 's1.json'; $out1 = Join-Path $TestDrive 'r1.json'
        '{"services":[{"name":"OnlySvc","status":"running"}]}' | Set-Content -LiteralPath $in1 -Encoding utf8
        $r1 = Export-ServiceHealthReport -InputJsonPath $in1 -OutputJsonPath $out1
        $r1.total | Should -Be 1
        $r1.healthy_count | Should -Be 1
        $r1.unhealthy_count | Should -Be 0
    }

    It 'matches status case-insensitively, sorts unhealthy_names, and preserves deep nested JSON' {
        $in = Join-Path $TestDrive 'deep.json'
        $out = Join-Path $TestDrive 'deep_out.json'
        @{
            services = @(
                @{ name = 'Zeta'; status = 'Stopped'; checks = @{ http = @{ probe = @{ code = 503 } } } }
                @{ name = 'Alpha'; status = 'stopped'; checks = @{ http = @{ probe = @{ code = 500 } } } }
                @{ name = 'Beta'; status = 'running'; checks = @{ http = @{ probe = @{ code = 200 } } } }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $in -Encoding utf8

        $r = Export-ServiceHealthReport -InputJsonPath $in -OutputJsonPath $out
        $r.healthy_count | Should -Be 1
        $r.unhealthy_count | Should -Be 2
        ($r.unhealthy_names -join ',') | Should -Be 'Alpha,Zeta'

        $saved = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json -Depth 10
        $beta = $saved.details | Where-Object { $_.name -eq 'Beta' } | Select-Object -First 1
        $beta.checks.http.probe.code | Should -Be 200
    }
}
