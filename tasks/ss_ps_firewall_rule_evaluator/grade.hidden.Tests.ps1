#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_firewall_rule_evaluator Hidden Grading' {
    It 'enforces ExplicitBlock overriding ExplicitAllow regardless of order, ignores disabled/wrong-profile rules, and default-denies' {
        $rules = @(
            @{ Name = 'Allow-Web'; Enabled = $true; Profile = 'Domain,Private'; Direction = 'Inbound'; Action = 'Allow'; Protocol = 'TCP'; RemoteCidr = '192.168.0.0/16'; LocalPort = '80,443,8000-8080' }
            @{ Name = 'Block-BadSubnet'; Enabled = $true; Profile = 'Any'; Direction = 'Inbound'; Action = 'Block'; Protocol = 'TCP'; RemoteCidr = '192.168.99.0/24'; LocalPort = '443' }
            @{ Name = 'Disabled-Block'; Enabled = $false; Profile = 'Any'; Direction = 'Inbound'; Action = 'Block'; Protocol = 'Any'; RemoteCidr = 'Any'; LocalPort = 'Any' }
            @{ Name = 'Public-Only-Allow'; Enabled = $true; Profile = 'Public'; Direction = 'Inbound'; Action = 'Allow'; Protocol = 'TCP'; RemoteCidr = 'Any'; LocalPort = '8443' }
        )

        # Allowed on port range in 192.168.1.5
        $r1 = Test-FirewallPacket -Rules $rules -Packet @{ Profile = 'Private'; Direction = 'Inbound'; Protocol = 'TCP'; RemoteIp = '192.168.1.5'; LocalPort = 8050 }
        $r1.Decision | Should -Be 'Allow'
        $r1.Reason | Should -Be 'ExplicitAllow'
        $r1.MatchedRule | Should -Be 'Allow-Web'

        # Block overrides Allow even though Allow appeared first
        $r2 = Test-FirewallPacket -Rules $rules -Packet @{ Profile = 'Domain'; Direction = 'Inbound'; Protocol = 'TCP'; RemoteIp = '192.168.99.42'; LocalPort = 443 }
        $r2.Decision | Should -Be 'Block'
        $r2.Reason | Should -Be 'ExplicitBlock'
        $r2.MatchedRule | Should -Be 'Block-BadSubnet'

        # Wrong profile -> DefaultDeny
        $r3 = Test-FirewallPacket -Rules $rules -Packet @{ Profile = 'Private'; Direction = 'Inbound'; Protocol = 'TCP'; RemoteIp = '10.0.0.5'; LocalPort = 8443 }
        $r3.Decision | Should -Be 'Block'
        $r3.Reason | Should -Be 'DefaultDeny'
        $r3.MatchedRule | Should -BeNullOrEmpty
    }

    It 'handles high-bit IPv4 CIDRs >= 128.0.0.0 without overflow' {
        $rules = @(
            @{ Name = 'Allow-High'; Enabled = $true; Profile = 'Any'; Direction = 'Outbound'; Action = 'Allow'; Protocol = 'UDP'; RemoteCidr = '203.0.113.0/24'; LocalPort = '53' }
        )
        $r = Test-FirewallPacket -Rules $rules -Packet @{ Profile = 'Public'; Direction = 'Outbound'; Protocol = 'UDP'; RemoteIp = '203.0.113.200'; LocalPort = 53 }
        $r.Decision | Should -Be 'Allow'
        $r.MatchedRule | Should -Be 'Allow-High'
    }
}
