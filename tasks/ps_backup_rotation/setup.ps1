Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\BackupRotation'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-BackupRotation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BackupDir,
        [int]$KeepDaily = 3,
        [int]$KeepWeekly = 2,
        [int]$KeepMonthly = 2,
        [int]$LockTtlMinutes = 30
    )

    $lockPath = Join-Path $BackupDir '.rotation.lock'
    # BUG 2: never recovers stale lockfile
    if (Test-Path $lockPath) {
        throw "Lockfile exists at $lockPath"
    }
    Set-Content -Path $lockPath -Value "$PID" -Encoding utf8

    # BUG 3: uses -Path (breaks on [brackets] in directory/file names)
    $files = @(Get-ChildItem -Path $BackupDir -Filter '*.bak' -File | Sort-Object Name -Descending)
    # BUG 1: ignores weekly and monthly retention
    $keep = @($files | Select-Object -First $KeepDaily)
    $pruned = 0
    foreach ($f in $files) {
        if ($f.FullName -notin $keep.FullName) {
            Remove-Item -Path $f.FullName -Force
            $pruned++
        }
    }

    # BUG 4: no SHA256 manifest, lock not cleaned in finally
    Remove-Item -Path $lockPath -Force
    return [PSCustomObject]@{
        Retained = $keep.Count
        Pruned   = $pruned
    }
}

Export-ModuleMember -Function Invoke-BackupRotation
'@
Set-Content -LiteralPath "$root\BackupRotation.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\BackupRotation\BackupRotation.psm1' -Force
}

Describe 'BackupRotation Smoke Test' {
    It 'retains newest daily backups and prunes excess' {
        $dir = Join-Path $TestDrive 'baks'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        foreach ($d in @('2026-05-01','2026-05-02','2026-05-03','2026-05-04')) {
            Set-Content (Join-Path $dir "db_$d.bak") "data-$d" -Encoding utf8
        }
        $res = Invoke-BackupRotation -BackupDir $dir -KeepDaily 2 -KeepWeekly 0 -KeepMonthly 0
        $res.Retained | Should -Be 2
        $res.Pruned | Should -Be 2
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
