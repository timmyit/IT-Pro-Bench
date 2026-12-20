#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_unc_path_normalizer Hidden Grading' {
    It 'normalizes slashes, lowercases server/share, preserves subpath case, and resolves . and ..' {
        ConvertTo-NormalizedUncPath -Path '//FileSrv01/Finance//2026/./Q1/../Q2/Report.xlsx' |
            Should -Be '\\filesrv01\finance\2026\Q2\Report.xlsx'
        ConvertTo-NormalizedUncPath -Path '\\SRV01\Share\' | Should -Be '\\srv01\share'
        ConvertTo-NormalizedUncPath -Path '\\SRV01\Share\a\b\..\..' | Should -Be '\\srv01\share'
    }

    It 'throws on invalid UNC paths and traversal above share root' {
        { ConvertTo-NormalizedUncPath -Path 'C:\Windows\System32' } | Should -Throw
        { ConvertTo-NormalizedUncPath -Path '\\onlyserver' } | Should -Throw
        { ConvertTo-NormalizedUncPath -Path '\\srv\share\..\secret' } | Should -Throw
        { ConvertTo-NormalizedUncPath -Path '\\srv\share\a\..\..\secret' } | Should -Throw
    }
}
