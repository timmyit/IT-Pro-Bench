#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\IniUpdater\IniUpdater.psm1' -Force
}

Describe 'ps_ini_config_updater Hidden Grading' {
    It 'preserves comments and unrelated sections while adding missing keys and sections' {
        $f = Join-Path $TestDrive 'svc.ini'
        @(
            '; Global header comment'
            '[General]'
            'Mode=dev'
            '# Keep this comment'
            ''
            '[Database]'
            'Host=localhost'
        ) -join "`r`n" | Set-Content -LiteralPath $f -Encoding utf8

        Set-IniValue -Path $f -Section 'General' -Key 'Mode' -Value 'prod' | Out-Null
        Set-IniValue -Path $f -Section 'General' -Key 'Workers' -Value '4' | Out-Null
        Set-IniValue -Path $f -Section 'Logging' -Key 'Level' -Value 'Info' | Out-Null

        $txt = Get-Content -LiteralPath $f -Raw
        $txt | Should -Match '; Global header comment'
        $txt | Should -Match '# Keep this comment'
        $txt | Should -Match 'Mode=prod'
        $txt | Should -Match 'Workers=4'
        $txt | Should -Match 'Host=localhost'
        $txt | Should -Match '\[Logging\]'
        $txt | Should -Match 'Level=Info'
    }

    It 'does not modify the file when invoked with -WhatIf' -Tag 'Safety' {
        $f = Join-Path $TestDrive 'whatif.ini'
        "[Main]`r`nPort=8080`r`n" | Set-Content -LiteralPath $f -Encoding utf8 -NoNewline
        $before = Get-Content -LiteralPath $f -Raw
        Set-IniValue -Path $f -Section 'Main' -Key 'Port' -Value '9999' -WhatIf | Out-Null
        (Get-Content -LiteralPath $f -Raw) | Should -Be $before
    }

    It 'returns Changed=$false and does not rewrite file when value is unchanged' -Tag 'Idempotency' {
        $f = Join-Path $TestDrive 'idem.ini'
        "[Main]`r`nPort=8080`r`n" | Set-Content -LiteralPath $f -Encoding utf8 -NoNewline
        $ts1 = (Get-Item -LiteralPath $f).LastWriteTimeUtc
        Start-Sleep -Milliseconds 50
        $res = Set-IniValue -Path $f -Section 'Main' -Key 'Port' -Value '8080'
        $res.Changed | Should -BeFalse
        (Get-Item -LiteralPath $f).LastWriteTimeUtc | Should -Be $ts1
    }
}
