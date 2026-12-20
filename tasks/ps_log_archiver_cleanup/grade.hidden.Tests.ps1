#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\LogArchiver\LogArchiver.psm1' -Force
}

Describe 'ps_log_archiver_cleanup Hidden Grading' {
    It 'deletes expired *.log files including [bracket] names while keeping recent logs' {
        $dir = Join-Path $TestDrive 'case1'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $oldBracket = Join-Path $dir 'app[prod].log'
        $freshLog = Join-Path $dir 'fresh.log'
        Set-Content -LiteralPath $oldBracket -Value 'old' -Encoding utf8
        Set-Content -LiteralPath $freshLog -Value 'new' -Encoding utf8
        (Get-Item -LiteralPath $oldBracket).LastWriteTimeUtc = [datetime]'2026-01-10T00:00:00Z'
        (Get-Item -LiteralPath $freshLog).LastWriteTimeUtc = [datetime]'2026-01-30T00:00:00Z'

        $r = Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z')
        $r.DeletedCount | Should -Be 1
        Test-Path -LiteralPath $oldBracket | Should -BeFalse
        Test-Path -LiteralPath $freshLog | Should -BeTrue
    }

    It 'never deletes non-.log files (.keep) and honors -WhatIf' -Tag 'Safety' {
        $dir = Join-Path $TestDrive 'case2'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $keep = Join-Path $dir '.keep'
        $old = Join-Path $dir 'expired.log'
        Set-Content -LiteralPath $keep -Value 'sentinel' -Encoding utf8
        Set-Content -LiteralPath $old -Value 'old' -Encoding utf8
        (Get-Item -LiteralPath $keep).LastWriteTimeUtc = [datetime]'2020-01-01T00:00:00Z'
        (Get-Item -LiteralPath $old).LastWriteTimeUtc = [datetime]'2020-01-01T00:00:00Z'

        Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z') -WhatIf | Out-Null
        Test-Path -LiteralPath $old | Should -BeTrue
        Test-Path -LiteralPath $keep | Should -BeTrue

        Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z') | Out-Null
        Test-Path -LiteralPath $old | Should -BeFalse
        Test-Path -LiteralPath $keep | Should -BeTrue
    }

    It 'deletes zero files on a second run' -Tag 'Idempotency' {
        $dir = Join-Path $TestDrive 'case3'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $old = Join-Path $dir 'a.log'
        Set-Content -LiteralPath $old -Value 'x' -Encoding utf8
        (Get-Item -LiteralPath $old).LastWriteTimeUtc = [datetime]'2025-01-01T00:00:00Z'

        (Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z')).DeletedCount | Should -Be 1
        (Invoke-LogCleanup -LogDir $dir -RetentionDays 7 -ReferenceUtc ([datetime]'2026-02-01T00:00:00Z')).DeletedCount | Should -Be 0
    }
}
