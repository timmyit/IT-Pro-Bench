#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_reg_policy_merger Hidden Grading' {
    It 'merges ordered .reg policies, handles [-Key] and =- deletions, unescapes strings, and computes structured diff' {
        $base = @'
Windows Registry Editor Version 5.00
; Baseline security policy

[HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent]
@="default-v1"
"LogPath"="C:\\ProgramData\\Corp\\agent.log"
"TimeoutSec"=dword:0000001e
"LegacyFlag"=dword:00000001

[HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated]
"Old"="yes"

[HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated\Child]
"Sub"="also-deleted"
'@

        $override = @'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent]
"TimeoutSec"=dword:0000003c
"LegacyFlag"=-
"Banner"="Hello \"World\""

[-HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated]
'@

        $res = Merge-RegPolicies -PolicyTexts @($base, $override)
        $agent = $res.Keys['HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent']
        $agent | Should -Not -BeNullOrEmpty
        $agent['@'] | Should -Be 'default-v1'
        $agent['LogPath'] | Should -Be 'C:\ProgramData\Corp\agent.log'
        $agent['TimeoutSec'] | Should -Be ([uint32]60)
        $agent['Banner'] | Should -Be 'Hello "World"'
        $agent.ContainsKey('LegacyFlag') | Should -BeFalse

        # Deprecated key and its child subkey must be gone
        $res.Keys.ContainsKey('HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated') | Should -BeFalse
        $res.Keys.ContainsKey('HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated\Child') | Should -BeFalse

        # Diff checks
        $res.Diff.Added | Should -Contain 'HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent\Banner'
        $res.Diff.Modified | Should -Contain 'HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent\TimeoutSec'
        $res.Diff.Removed | Should -Contain 'HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Agent\LegacyFlag'
        $res.Diff.Removed | Should -Contain 'HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated\Old'
        $res.Diff.Removed | Should -Contain 'HKEY_LOCAL_MACHINE\SOFTWARE\Corp\Deprecated\Child\Sub'
    }
}
