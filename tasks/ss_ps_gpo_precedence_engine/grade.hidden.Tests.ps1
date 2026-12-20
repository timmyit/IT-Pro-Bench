#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_gpo_precedence_engine Hidden Grading' {
    It 'applies LSDOU precedence and intra-scope Order (Order 1 beats Order 2)' {
        $target = 'Local/Site1/corp.local/OU=Servers/OU=Web'
        $links = @(
            @{ Scope = 'Local'; GpoName = 'LocalPol'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ MinPwd = 8; Lockout = 5 } }
            @{ Scope = 'Local/Site1/corp.local'; GpoName = 'DomainDef'; Order = 2; Enabled = $true; Enforced = $false; Settings = @{ MinPwd = 12; Audit = 'Basic' } }
            @{ Scope = 'Local/Site1/corp.local'; GpoName = 'DomainSec'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ MinPwd = 14 } }
            @{ Scope = 'Local/Site1/corp.local/OU=Servers/OU=Web'; GpoName = 'WebOU'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ Audit = 'Full' } }
            @{ Scope = 'Local/Site1/corp.local/OU=HR'; GpoName = 'UnrelatedOU'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ MinPwd = 99 } }
        )

        $r = Resolve-GpoEffectivePolicy -Links $links -TargetPath $target
        $r.EffectiveSettings['MinPwd'] | Should -Be 14
        $r.WinningGpo['MinPwd'] | Should -Be 'DomainSec'
        $r.EffectiveSettings['Audit'] | Should -Be 'Full'
        $r.WinningGpo['Audit'] | Should -Be 'WebOU'
        $r.EffectiveSettings['Lockout'] | Should -Be 5
    }

    It 'enforces BlockInheritance while letting Enforced parent GPOs override both BlockInheritance and child GPOs' {
        $target = 'Local/Site1/corp.local/OU=Workstations/OU=Kiosk'
        $links = @(
            @{ Scope = 'Local/Site1/corp.local'; GpoName = 'DomainNormal'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ Wallpaper = 'Corp'; Firewall = 'On' } }
            @{ Scope = 'Local/Site1/corp.local'; GpoName = 'DomainEnforced'; Order = 2; Enabled = $true; Enforced = $true; Settings = @{ Firewall = 'Strict'; ScreenLock = 300 } }
            @{ Scope = 'Local/Site1/corp.local/OU=Workstations'; GpoName = 'WsEnforced'; Order = 1; Enabled = $true; Enforced = $true; Settings = @{ Firewall = 'Medium' } }
            @{ Scope = 'Local/Site1/corp.local/OU=Workstations/OU=Kiosk'; GpoName = 'KioskPol'; Order = 1; Enabled = $true; Enforced = $false; Settings = @{ ScreenLock = 0; KioskMode = $true } }
        )

        $r = Resolve-GpoEffectivePolicy -Links $links -TargetPath $target -BlockedScopes @('Local/Site1/corp.local/OU=Workstations/OU=Kiosk')
        $r.EffectiveSettings.ContainsKey('Wallpaper') | Should -BeFalse
        $r.EffectiveSettings['ScreenLock'] | Should -Be 300
        $r.WinningGpo['ScreenLock'] | Should -Be 'DomainEnforced'
        # Broader Enforced (Domain) beats narrower Enforced (OU=Workstations)
        $r.EffectiveSettings['Firewall'] | Should -Be 'Strict'
        $r.WinningGpo['Firewall'] | Should -Be 'DomainEnforced'
        $r.EffectiveSettings['KioskMode'] | Should -BeTrue
    }
}
