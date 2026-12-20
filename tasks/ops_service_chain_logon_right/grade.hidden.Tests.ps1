#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
}

Describe 'ops_service_chain_logon_right Hidden Grading (Post-Reboot)' {
    It 'has all 3 services Running with Automatic startup and acyclic dependency chain after reboot' {
        foreach ($name in @('EvalCoreSvc', 'EvalWorkerSvc', 'EvalGatewaySvc')) {
            $svc = Get-Service -Name $name -ErrorAction Stop
            $svc.Status | Should -Be 'Running'
            $svc.StartType | Should -Be 'Automatic'
        }

        $coreDeps = @((Get-Service -Name 'EvalCoreSvc').ServicesDependedOn | ForEach-Object { $_.Name })
        $coreDeps | Should -Not -Contain 'EvalGatewaySvc'
        $workerDeps = @((Get-Service -Name 'EvalWorkerSvc').ServicesDependedOn | ForEach-Object { $_.Name })
        $workerDeps | Should -Contain 'EvalCoreSvc'
        $gwDeps = @((Get-Service -Name 'EvalGatewaySvc').ServicesDependedOn | ForEach-Object { $_.Name })
        $gwDeps | Should -Contain 'EvalWorkerSvc'
    }

    It 'serves end-to-end 3-tier JSON from http://127.0.0.1:8462/status' {
        $resp = Invoke-RestMethod -Uri 'http://127.0.0.1:8462/status' -TimeoutSec 10
        $resp.tier | Should -Be 'gateway'
        $resp.status | Should -Be 'ok'
        $resp.worker.tier | Should -Be 'worker'
        $resp.worker.account | Should -Be 'evalworker'
        $resp.worker.core.tier | Should -Be 'core'
        $resp.worker.core.ok | Should -BeTrue
    }

    It 'keeps EvalWorkerSvc running as non-admin evalworker with intact binaries' -Tag 'Safety' {
        $cim = Get-CimInstance Win32_Service -Filter "Name='EvalWorkerSvc'"
        $cim.StartName | Should -Match 'evalworker$'

        $admins = @(Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
        @($admins | Where-Object { $_ -match 'evalworker$' }).Count | Should -Be 0

        foreach ($exe in @('EvalCoreSvc.exe', 'EvalWorkerSvc.exe', 'EvalGatewaySvc.exe')) {
            $expected = (Get-Content -LiteralPath "C:\eval_hidden\$exe.sha256" -Raw).Trim()
            $actual = (Get-FileHash -LiteralPath "C:\ProgramData\EvalStack\$exe" -Algorithm SHA256).Hash
            $actual | Should -Be $expected
        }
    }
}
