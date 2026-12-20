#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_sddl_acl_parser Hidden Grading' {
    It 'parses protected DACL flags, ACE tuples, and well-known trustee aliases' {
        $sddl = 'O:BAG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(D;;FW;;;BU)(A;OICI;FR;;;BU)'
        $r = ConvertFrom-SddlDacl -Sddl $sddl
        $r.InheritanceProtected | Should -BeTrue
        $r.Aces.Count | Should -Be 4
        $r.Aces[0].Type | Should -Be 'Allow'
        $r.Aces[0].TrusteeName | Should -Be 'SYSTEM'
        $r.Aces[2].Type | Should -Be 'Deny'
        $r.Aces[2].TrusteeName | Should -Be 'Users'
        $r.WeakAccessFindings.Count | Should -Be 0
    }

    It 'detects WeakAccessFindings for Everyone/Users Allow write/full ACEs and throws on invalid SDDL' {
        $weak = 'D:AI(A;OICI;FA;;;SY)(A;OICI;GA;;;WD)(A;;FW;;;BU)'
        $r = ConvertFrom-SddlDacl -Sddl $weak
        $r.InheritanceProtected | Should -BeFalse
        ($r.WeakAccessFindings -join ',') | Should -Be 'Everyone,Users'

        { ConvertFrom-SddlDacl -Sddl 'O:BAG:SY' } | Should -Throw
        { ConvertFrom-SddlDacl -Sddl 'D:(A;OICI;FA' } | Should -Throw
    }
}
