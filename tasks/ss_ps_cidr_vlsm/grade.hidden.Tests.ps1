#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    $sol = 'C:\work\solution.ps1'
    if (-not (Test-Path -LiteralPath $sol)) {
        throw "Solution file not found at $sol"
    }
    . $sol
}

Describe 'ss_ps_cidr_vlsm Hidden Grading' {
    Context 'Get-SubnetInfo' {
        It 'computes standard /24 correctly and canonicalizes host bits' {
            $r = Get-SubnetInfo -Cidr '192.168.10.42/24'
            $r.Cidr | Should -Be '192.168.10.0/24'
            $r.Network | Should -Be '192.168.10.0'
            $r.Broadcast | Should -Be '192.168.10.255'
            $r.Netmask | Should -Be '255.255.255.0'
            $r.PrefixLength | Should -Be 24
            $r.TotalAddresses | Should -Be 256
            $r.UsableHosts | Should -Be 254
            $r.FirstUsable | Should -Be '192.168.10.1'
            $r.LastUsable | Should -Be '192.168.10.254'
        }

        It 'handles /32 host route and /31 RFC 3021 point-to-point' {
            $r32 = Get-SubnetInfo -Cidr '203.0.113.7/32'
            $r32.UsableHosts | Should -Be 1
            $r32.FirstUsable | Should -Be '203.0.113.7'
            $r32.LastUsable | Should -Be '203.0.113.7'
            $r32.Netmask | Should -Be '255.255.255.255'

            $r31 = Get-SubnetInfo -Cidr '198.51.100.11/31'
            $r31.Cidr | Should -Be '198.51.100.10/31'
            $r31.UsableHosts | Should -Be 2
            $r31.FirstUsable | Should -Be '198.51.100.10'
            $r31.LastUsable | Should -Be '198.51.100.11'
            $r31.Netmask | Should -Be '255.255.255.254'
        }

        It 'handles /0 and high-bit ranges >= 128.0.0.0 without signed int overflow' {
            $r0 = Get-SubnetInfo -Cidr '0.0.0.0/0'
            $r0.Network | Should -Be '0.0.0.0'
            $r0.Broadcast | Should -Be '255.255.255.255'
            $r0.Netmask | Should -Be '0.0.0.0'
            $r0.TotalAddresses | Should -Be ([uint64]4294967296)
            $r0.UsableHosts | Should -Be ([uint64]4294967294)

            $rHigh = Get-SubnetInfo -Cidr '224.0.0.1/20'
            $rHigh.Network | Should -Be '224.0.0.0'
            $rHigh.Broadcast | Should -Be '224.0.15.255'
            $rHigh.FirstUsable | Should -Be '224.0.0.1'
            $rHigh.LastUsable | Should -Be '224.0.15.254'
        }

        It 'throws on invalid CIDR input' {
            { Get-SubnetInfo -Cidr '10.0.0.1/33' } | Should -Throw
            { Get-SubnetInfo -Cidr '999.0.0.1/24' } | Should -Throw
            { Get-SubnetInfo -Cidr 'not-a-cidr' } | Should -Throw
        }
    }

    Context 'Test-CidrOverlap' {
        It 'detects containment, equality, and disjoint high-bit ranges' {
            Test-CidrOverlap -CidrA '10.0.0.0/16' -CidrB '10.0.5.0/24' | Should -BeTrue
            Test-CidrOverlap -CidrA '192.168.1.0/25' -CidrB '192.168.1.128/25' | Should -BeFalse
            Test-CidrOverlap -CidrA '200.10.0.0/23' -CidrB '200.10.1.0/24' | Should -BeTrue
            Test-CidrOverlap -CidrA '128.0.0.0/1' -CidrB '127.0.0.0/8' | Should -BeFalse
        }
    }

    Context 'Split-VlsmBlock' {
        It 'packs largest requests first, aligns boundaries, and returns sorted allocations' {
            $allocs = @(Split-VlsmBlock -Supernet '10.20.0.0/24' -HostCounts @(10, 60, 2, 25, 1))
            $allocs.Count | Should -Be 5
            $allocs[0].Cidr | Should -Be '10.20.0.0/26'
            $allocs[0].RequestedHosts | Should -Be 60
            $allocs[1].Cidr | Should -Be '10.20.0.64/27'
            $allocs[1].RequestedHosts | Should -Be 25
            $allocs[2].Cidr | Should -Be '10.20.0.96/28'
            $allocs[2].RequestedHosts | Should -Be 10
            $allocs[3].Cidr | Should -Be '10.20.0.112/31'
            $allocs[3].RequestedHosts | Should -Be 2
            $allocs[4].Cidr | Should -Be '10.20.0.114/32'
            $allocs[4].RequestedHosts | Should -Be 1

            # Verify zero pairwise overlaps
            for ($i = 0; $i -lt $allocs.Count; $i++) {
                for ($j = $i + 1; $j -lt $allocs.Count; $j++) {
                    Test-CidrOverlap -CidrA $allocs[$i].Cidr -CidrB $allocs[$j].Cidr | Should -BeFalse
                }
            }
        }

        It 'throws when supernet space is exhausted' {
            { Split-VlsmBlock -Supernet '192.168.1.0/26' -HostCounts @(30, 30, 2) } | Should -Throw
        }
    }

    Context 'Get-Supernet' {
        It 'computes minimal covering CIDR across high-bit and multi-block inputs' {
            Get-Supernet -Cidrs @('192.168.0.0/24', '192.168.1.0/24', '192.168.2.0/24') | Should -Be '192.168.0.0/22'
            Get-Supernet -Cidrs @('10.1.0.5/32', '10.1.0.6/32') | Should -Be '10.1.0.4/30'
            Get-Supernet -Cidrs @('0.0.0.0/1', '128.0.0.0/1') | Should -Be '0.0.0.0/0'
        }
    }
}
