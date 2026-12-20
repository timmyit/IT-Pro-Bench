#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\DagDeploy\DagDeploy.psm1' -Force
}

Describe 'ps_dag_deployment_runner Hidden Grading' {
    It 'executes DAG in topological order with deterministic alphabetical tie-breaking' {
        $state = Join-Path $TestDrive 'topo.json'
        $order = [System.Collections.Generic.List[string]]::new()
        $steps = @(
            @{ Id = 'deploy'; DependsOn = @('build_b', 'build_a'); Action = { $order.Add('deploy') }; Rollback = {} }
            @{ Id = 'build_b'; DependsOn = @('init'); Action = { $order.Add('build_b') }; Rollback = {} }
            @{ Id = 'build_a'; DependsOn = @('init'); Action = { $order.Add('build_a') }; Rollback = {} }
            @{ Id = 'init'; DependsOn = @(); Action = { $order.Add('init') }; Rollback = {} }
        )
        $r = Invoke-DagDeployment -Steps $steps -StatePath $state
        $r.Success | Should -BeTrue
        ($r.Executed -join ',') | Should -Be 'init,build_a,build_b,deploy'
    }

    It 'throws on circular or missing dependencies before running any step' -Tag 'Safety' {
        $state = Join-Path $TestDrive 'cyc.json'
        $ran = $false
        $cyclic = @(
            @{ Id = 'a'; DependsOn = @('b'); Action = { $ran = $true }; Rollback = {} }
            @{ Id = 'b'; DependsOn = @('a'); Action = { $ran = $true }; Rollback = {} }
        )
        { Invoke-DagDeployment -Steps $cyclic -StatePath $state } | Should -Throw
        $ran | Should -BeFalse

        $missing = @(
            @{ Id = 'a'; DependsOn = @('ghost'); Action = { $ran = $true }; Rollback = {} }
        )
        { Invoke-DagDeployment -Steps $missing -StatePath $state } | Should -Throw
        $ran | Should -BeFalse
    }

    It 'rolls back completed steps in reverse order on failure and does not persist failed run' -Tag 'Safety' {
        $state = Join-Path $TestDrive 'rb.json'
        $rbLog = [System.Collections.Generic.List[string]]::new()
        $steps = @(
            @{ Id = 's1'; DependsOn = @(); Action = {}; Rollback = { $rbLog.Add('s1') } }
            @{ Id = 's2'; DependsOn = @('s1'); Action = {}; Rollback = { $rbLog.Add('s2') } }
            @{ Id = 's3'; DependsOn = @('s2'); Action = { throw 'boom' }; Rollback = { $rbLog.Add('s3') } }
            @{ Id = 's4'; DependsOn = @('s3'); Action = { $rbLog.Add('SHOULD_NOT_RUN') }; Rollback = {} }
        )
        $r = Invoke-DagDeployment -Steps $steps -StatePath $state
        $r.Success | Should -BeFalse
        $r.FailedStep | Should -Be 's3'
        ($r.RolledBack -join ',') | Should -Be 's2,s1'
        ($rbLog -join ',') | Should -Be 's2,s1'
    }

    It 'skips already-completed steps persisted in StatePath on re-run' -Tag 'Idempotency' {
        $state = Join-Path $TestDrive 'idem.json'
        $runs = 0
        $steps = @(
            @{ Id = 'a'; DependsOn = @(); Action = { $script:runs++ }; Rollback = {} }
            @{ Id = 'b'; DependsOn = @('a'); Action = { $script:runs++ }; Rollback = {} }
        )
        $script:runs = 0
        $r1 = Invoke-DagDeployment -Steps $steps -StatePath $state
        $r1.Success | Should -BeTrue
        $script:runs | Should -Be 2

        $r2 = Invoke-DagDeployment -Steps $steps -StatePath $state
        $r2.Success | Should -BeTrue
        $r2.Executed.Count | Should -Be 0
        $r2.Skipped.Count | Should -Be 2
        $script:runs | Should -Be 2
    }
}
