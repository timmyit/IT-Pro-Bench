#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_ntfs_effective_acl Hidden Grading' {
    BeforeAll {
        $script:Tree = @(
            [PSCustomObject]@{
                Path                = 'C:\Data'
                InheritanceDisabled = $false
                Aces                = @(
                    [PSCustomObject]@{ Identity = 'DOMAIN\Users'; Type = 'Allow'; Rights = @('Read', 'Execute'); IsInherited = $false }
                )
            }
            [PSCustomObject]@{
                Path                = 'C:\Data\Finance'
                InheritanceDisabled = $false
                Aces                = @(
                    [PSCustomObject]@{ Identity = 'DOMAIN\Users'; Type = 'Allow'; Rights = @('Read', 'Execute'); IsInherited = $true }
                    [PSCustomObject]@{ Identity = 'DOMAIN\Contractors'; Type = 'Deny'; Rights = @('Write', 'Delete'); IsInherited = $true }
                    [PSCustomObject]@{ Identity = 'DOMAIN\Alice'; Type = 'Allow'; Rights = @('Write'); IsInherited = $false }
                    [PSCustomObject]@{ Identity = 'DOMAIN\FinanceTeam'; Type = 'Deny'; Rights = @('Delete'); IsInherited = $false }
                )
            }
            [PSCustomObject]@{
                Path                = 'C:\Data\Finance\Vault'
                InheritanceDisabled = $true
                Aces                = @(
                    [PSCustomObject]@{ Identity = 'DOMAIN\Admins'; Type = 'Allow'; Rights = @('FullControl'); IsInherited = $false }
                    [PSCustomObject]@{ Identity = 'DOMAIN\Auditors'; Type = 'Deny'; Rights = @('Delete'); IsInherited = $false }
                )
            }
        )
    }

    It 'enforces Explicit Allow overriding Inherited Deny and Explicit Deny overriding Explicit Allow' {
        $r = Get-EffectiveNtfsPermission -AclTree $script:Tree -Path 'C:\Data\Finance' `
            -Principals @('DOMAIN\Alice', 'DOMAIN\Users', 'DOMAIN\Contractors', 'DOMAIN\FinanceTeam')
        # Read, Execute (Inherited Allow); Write (Explicit Allow overrides Inherited Deny); Delete (Explicit Deny)
        $r.EffectiveRights | Should -Contain 'Read'
        $r.EffectiveRights | Should -Contain 'Execute'
        $r.EffectiveRights | Should -Contain 'Write'
        $r.EffectiveRights | Should -Not -Contain 'Delete'
        $r.DeniedRights | Should -Contain 'Delete'
        $r.BrokenInheritance | Should -BeFalse
    }

    It 'expands FullControl and subtracts Explicit Deny on Vault with BrokenInheritance=$true' {
        $r = Get-EffectiveNtfsPermission -AclTree $script:Tree -Path 'C:\Data\Finance\Vault' `
            -Principals @('DOMAIN\Admins', 'DOMAIN\Auditors')
        $r.EffectiveRights | Should -Contain 'Read'
        $r.EffectiveRights | Should -Contain 'Write'
        $r.EffectiveRights | Should -Contain 'Execute'
        $r.EffectiveRights | Should -Not -Contain 'Delete'
        $r.EffectiveRights | Should -Not -Contain 'FullControl'
        $r.DeniedRights | Should -Contain 'Delete'
        $r.BrokenInheritance | Should -BeTrue
    }

    It 'lists all BrokenInheritance nodes sorted ascending' {
        $broken = @(Find-BrokenInheritanceNodes -AclTree $script:Tree)
        $broken.Count | Should -Be 1
        $broken[0] | Should -Be 'C:\Data\Finance\Vault'
    }
}
