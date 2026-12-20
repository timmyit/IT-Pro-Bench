Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\LogArchiver'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-LogCleanup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$LogDir,
        [int]$RetentionDays = 7,
        [datetime]$ReferenceUtc = (Get-Date).ToUniversalTime()
    )

    $deleted = 0
    # BUG 1, 2, 3, 4: deletes all files (not just *.log), ignores RetentionDays, uses -Path (breaks [brackets]), ignores -WhatIf
    foreach ($f in @(Get-ChildItem -Path $LogDir -File)) {
        Remove-Item -Path $f.FullName -Force
        $deleted++
    }
    return [PSCustomObject]@{ DeletedCount = $deleted }
}

Export-ModuleMember -Function Invoke-LogCleanup
'@
Set-Content -LiteralPath "$root\LogArchiver.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\LogArchiver\LogArchiver.psm1' -Force
}

Describe 'LogArchiver Smoke Test' {
    It 'deletes an expired plain log file' {
        $dir = Join-Path $TestDrive 'logs'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $f = Join-Path $dir 'old.log'
        Set-Content -LiteralPath $f -Value 'old' -Encoding utf8
        (Get-Item -LiteralPath $f).LastWriteTimeUtc = [datetime]'2026-01-01T00:00:00Z'

        $r = Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z')
        $r.DeletedCount | Should -Be 1
        Test-Path -LiteralPath $f | Should -BeFalse
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
