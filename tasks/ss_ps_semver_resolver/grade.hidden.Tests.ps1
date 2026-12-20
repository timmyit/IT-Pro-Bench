#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_semver_resolver Hidden Grading' {
    It 'compares major/minor/patch, prerelease rules, and ignores build metadata' {
        Compare-SemVer -VersionA '1.0.0-alpha' -VersionB '1.0.0-alpha.1' | Should -Be -1
        Compare-SemVer -VersionA '1.0.0-alpha.2' -VersionB '1.0.0-alpha.10' | Should -Be -1
        Compare-SemVer -VersionA '1.0.0-rc.1' -VersionB '1.0.0' | Should -Be -1
        Compare-SemVer -VersionA '1.2.3+build.1' -VersionB '1.2.3+build.99' | Should -Be 0
        Compare-SemVer -VersionA '2.0.0' -VersionB '1.9.9' | Should -Be 1
        { Compare-SemVer -VersionA '1.2' -VersionB '1.2.0' } | Should -Throw
    }

    It 'sorts SemVer arrays ascending' {
        $sorted = @(Sort-SemVer -Versions @('1.0.0', '1.0.0-beta.2', '1.0.0-alpha.10', '1.0.0-alpha.2', '0.9.9'))
        ($sorted -join ',') | Should -Be '0.9.9,1.0.0-alpha.2,1.0.0-alpha.10,1.0.0-beta.2,1.0.0'
    }

    It 'evaluates exact, compound comparator, and caret ranges' {
        Test-SemVerRange -Version '1.5.0' -Range '>=1.2.0 <2.0.0' | Should -BeTrue
        Test-SemVerRange -Version '2.0.0' -Range '>=1.2.0 <2.0.0' | Should -BeFalse
        Test-SemVerRange -Version '1.9.9' -Range '^1.2.3' | Should -BeTrue
        Test-SemVerRange -Version '2.0.0' -Range '^1.2.3' | Should -BeFalse
        Test-SemVerRange -Version '0.2.9' -Range '^0.2.3' | Should -BeTrue
        Test-SemVerRange -Version '0.3.0' -Range '^0.2.3' | Should -BeFalse
        Test-SemVerRange -Version '0.0.3' -Range '^0.0.3' | Should -BeTrue
        Test-SemVerRange -Version '0.0.4' -Range '^0.0.3' | Should -BeFalse
    }
}
