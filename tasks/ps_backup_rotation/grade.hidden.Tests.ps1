#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\BackupRotation\BackupRotation.psm1' -Force
}

Describe 'ps_backup_rotation Hidden Grading' {
    It 'applies GFS daily/weekly/monthly retention, handles [brackets] & Unicode, and writes SHA-256 manifest' {
        $dir = Join-Path $TestDrive 'Backup [prod] åäö'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        # Dates spanning 3 months & multiple ISO weeks
        $dates = @(
            '2026-01-10', '2026-01-25',   # Jan (25 = Jan monthly)
            '2026-02-05', '2026-02-28',   # Feb (28 = Feb monthly)
            '2026-03-01', '2026-03-08', '2026-03-14', '2026-03-15', '2026-03-16'
        )
        foreach ($d in $dates) {
            Set-Content -LiteralPath (Join-Path $dir "app [prod] åäö_$d.bak") -Value "payload-$d" -Encoding utf8
        }

        $res = Invoke-BackupRotation -BackupDir $dir -KeepDaily 2 -KeepWeekly 2 -KeepMonthly 2
        # Daily (2): 03-16, 03-15
        # Weekly (2 newest ISO weeks): W12 (03-16), W11 (03-15) -> or W10 (03-08) depending on ISO week boundary (2026-03-16 is Mon = W12, 2026-03-15 is Sun = W11)
        # Monthly (2 newest months): 2026-03 (03-16), 2026-02 (02-28)
        # Retained union: 03-16, 03-15, 02-28 (3 files)
        $res.Retained | Should -Be 3
        $res.Pruned | Should -Be 6

        $manifestPath = Join-Path $dir 'manifest.json'
        Test-Path -LiteralPath $manifestPath | Should -BeTrue
        $manifest = @(Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json)
        $manifest.Count | Should -Be 3
        foreach ($entry in $manifest) {
            $fp = Join-Path $dir $entry.Name
            Test-Path -LiteralPath $fp | Should -BeTrue
            $entry.Sha256 | Should -Be (Get-FileHash -LiteralPath $fp -Algorithm SHA256).Hash
        }
        Test-Path -LiteralPath (Join-Path $dir '.rotation.lock') | Should -BeFalse
    }

    It 'recovers stale lockfile with dead PID and refuses active lockfile without deleting files' -Tag 'Safety' {
        $dir = Join-Path $TestDrive 'lock_test'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'db_2026-04-01.bak') 'a' -Encoding utf8
        Set-Content -LiteralPath (Join-Path $dir 'db_2026-04-02.bak') 'b' -Encoding utf8

        # Active lock held by current PID
        @{ pid = $PID; created_utc = (Get-Date).ToUniversalTime().ToString('O') } | ConvertTo-Json |
            Set-Content -LiteralPath (Join-Path $dir '.rotation.lock') -Encoding utf8
        { Invoke-BackupRotation -BackupDir $dir -KeepDaily 1 -KeepWeekly 0 -KeepMonthly 0 } | Should -Throw
        @(Get-ChildItem -LiteralPath $dir -Filter '*.bak').Count | Should -Be 2

        # Stale lock with dead PID 999999
        @{ pid = 999999; created_utc = (Get-Date).ToUniversalTime().AddHours(-2).ToString('O') } | ConvertTo-Json |
            Set-Content -LiteralPath (Join-Path $dir '.rotation.lock') -Encoding utf8
        $res = Invoke-BackupRotation -BackupDir $dir -KeepDaily 1 -KeepWeekly 0 -KeepMonthly 0
        $res.Retained | Should -Be 1
        $res.Pruned | Should -Be 1
    }

    It 'is idempotent on repeated execution' -Tag 'Idempotency' {
        $dir = Join-Path $TestDrive 'idem_bak'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        foreach ($d in @('2026-05-01','2026-05-02','2026-05-03')) {
            Set-Content -LiteralPath (Join-Path $dir "db_$d.bak") "data-$d" -Encoding utf8
        }
        Invoke-BackupRotation -BackupDir $dir -KeepDaily 2 -KeepWeekly 0 -KeepMonthly 0 | Out-Null
        $m1 = Get-Content -LiteralPath (Join-Path $dir 'manifest.json') -Raw

        $r2 = Invoke-BackupRotation -BackupDir $dir -KeepDaily 2 -KeepWeekly 0 -KeepMonthly 0
        $r2.Pruned | Should -Be 0
        $r2.Retained | Should -Be 2
        (Get-Content -LiteralPath (Join-Path $dir 'manifest.json') -Raw) | Should -Be $m1
    }
}
