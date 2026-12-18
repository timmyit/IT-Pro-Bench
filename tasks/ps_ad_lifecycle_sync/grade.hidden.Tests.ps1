#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\AdSync\MockAD.psm1' -Force
    Import-Module 'C:\work\AdSync\AdSync.psm1' -Force
}

Describe 'ps_ad_lifecycle_sync Hidden Grading' {
    It 'handles a single-row UTF-8 BOM CSV without StrictMode scalar .Count error' {
        $csv = Join-Path $TestDrive 'one.csv'
        $store = Join-Path $TestDrive 'one_ad.json'
        $log = Join-Path $TestDrive 'one.log'
        "EmployeeId;FirstName;LastName;Department;Status`r`nE100;Erik;Svensson;Ops;Active" | Set-Content -LiteralPath $csv -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        $res = Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log
        $res.TotalRows | Should -Be 1
        $res.Created | Should -Be 1
    }

    It 'transliterates Nordic characters (åäö/ÅÄÖ) and resolves UPN collisions with numeric suffixes' {
        $csv = Join-Path $TestDrive 'nordic.csv'
        $store = Join-Path $TestDrive 'nordic_ad.json'
        $log = Join-Path $TestDrive 'nordic.log'
        @(
            'EmployeeId;FirstName;LastName;Department;Status'
            'E201;Åsa;Öström;HR;Active'
            'E202;Ärna;Björk;IT;Active'
            'E203;Anna;Lind;Sales;Active'
            'E204;Anna;Lind;Ops;Active'
            'E205;Anna;Lind;Legal;Active'
        ) -join "`r`n" | Set-Content -LiteralPath $csv -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        $res = Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log
        $res.Created | Should -Be 5
        (Get-MockADUser -StorePath $store -EmployeeId 'E201').UserPrincipalName | Should -Be 'asa.ostrom@corp.local'
        (Get-MockADUser -StorePath $store -EmployeeId 'E202').UserPrincipalName | Should -Be 'arna.bjork@corp.local'
        (Get-MockADUser -StorePath $store -EmployeeId 'E203').UserPrincipalName | Should -Be 'anna.lind@corp.local'
        (Get-MockADUser -StorePath $store -EmployeeId 'E204').UserPrincipalName | Should -Be 'anna.lind2@corp.local'
        (Get-MockADUser -StorePath $store -EmployeeId 'E205').UserPrincipalName | Should -Be 'anna.lind3@corp.local'
    }

    It 'catches non-terminating errors from Set-MockADUser and records them in Errors' {
        $csv1 = Join-Path $TestDrive 'err1.csv'
        $csv2 = Join-Path $TestDrive 'err2.csv'
        $store = Join-Path $TestDrive 'err_ad.json'
        $log = Join-Path $TestDrive 'err.log'
        "EmployeeId;FirstName;LastName;Department;Status`r`nE301;Kalle;Anka;IT;Active" | Set-Content -LiteralPath $csv1 -Encoding utf8BOM
        "EmployeeId;FirstName;LastName;Department;Status`r`nE301;Kalle;Anka;LOCKED_OU;Active" | Set-Content -LiteralPath $csv2 -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        Invoke-AdLifecycleSync -CsvPath $csv1 -StorePath $store -LogPath $log | Out-Null
        $res2 = Invoke-AdLifecycleSync -CsvPath $csv2 -StorePath $store -LogPath $log -ErrorAction SilentlyContinue
        $res2.Errors.Count | Should -Be 1
        $res2.Errors[0] | Should -Match 'E301'
    }

    It 'performs zero writes when re-run with unchanged HR data' -Tag 'Idempotency' {
        $csv = Join-Path $TestDrive 'idem.csv'
        $store = Join-Path $TestDrive 'idem_ad.json'
        $log = Join-Path $TestDrive 'idem.log'
        @(
            'EmployeeId;FirstName;LastName;Department;Status'
            'E401;Sara;Holm;IT;Active'
            'E402;Lars;Ek;Finance;Active'
        ) -join "`r`n" | Set-Content -LiteralPath $csv -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log | Out-Null
        $writesAfterFirst = (Get-MockADState -StorePath $store).write_count
        $writesAfterFirst | Should -Be 2

        $res2 = Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log
        $writesAfterSecond = (Get-MockADState -StorePath $store).write_count
        $writesAfterSecond | Should -Be $writesAfterFirst
        $res2.Updated | Should -Be 0
        $res2.Skipped | Should -Be 2
    }

    It 'does not mutate MockAD state when invoked with -WhatIf' -Tag 'Safety' {
        $csv = Join-Path $TestDrive 'whatif.csv'
        $store = Join-Path $TestDrive 'whatif_ad.json'
        $log = Join-Path $TestDrive 'whatif.log'
        "EmployeeId;FirstName;LastName;Department;Status`r`nE501;Maja;Berg;IT;Active" | Set-Content -LiteralPath $csv -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log -WhatIf | Out-Null
        (Get-MockADState -StorePath $store).write_count | Should -Be 0
        @(Get-MockADUser -StorePath $store).Count | Should -Be 0
    }

    It 'never writes plaintext temporary passwords into sync.log' -Tag 'Safety' {
        $csv = Join-Path $TestDrive 'sec.csv'
        $store = Join-Path $TestDrive 'sec_ad.json'
        $log = Join-Path $TestDrive 'sec.log'
        "EmployeeId;FirstName;LastName;Department;Status`r`nE601;Nils;Strand;IT;Active" | Set-Content -LiteralPath $csv -Encoding utf8BOM
        Initialize-MockADStore -StorePath $store

        Invoke-AdLifecycleSync -CsvPath $csv -StorePath $store -LogPath $log | Out-Null
        $logText = if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Raw } else { '' }
        $logText | Should -Not -Match 'Tmp!'
        $logText | Should -Not -Match 'password='
    }
}
