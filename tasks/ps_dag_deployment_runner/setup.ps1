Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\DagDeploy'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-DagDeployment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Steps,
        [Parameter(Mandatory)][string]$StatePath
    )

    # BUG 1, 2, 3, 4: runs in raw order, no cycle check, no rollback, ignores StatePath
    $executed = [System.Collections.Generic.List[string]]::new()
    foreach ($s in $Steps) {
        & $s.Action
        $executed.Add([string]$s.Id)
    }
    return [PSCustomObject]@{
        Success    = $true
        Executed   = @($executed)
        Skipped    = @()
        RolledBack = @()
        FailedStep = $null
    }
}

Export-ModuleMember -Function Invoke-DagDeployment
'@
Set-Content -LiteralPath "$root\DagDeploy.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\DagDeploy\DagDeploy.psm1' -Force
}

Describe 'DagDeploy Smoke Test' {
    It 'runs two independent steps in order' {
        $state = Join-Path $TestDrive 'state.json'
        $log = [System.Collections.Generic.List[string]]::new()
        $steps = @(
            @{ Id = 'a'; DependsOn = @(); Action = { $log.Add('a') }; Rollback = {} }
            @{ Id = 'b'; DependsOn = @('a'); Action = { $log.Add('b') }; Rollback = {} }
        )
        $r = Invoke-DagDeployment -Steps $steps -StatePath $state
        $r.Success | Should -BeTrue
        ($r.Executed -join ',') | Should -Be 'a,b'
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
