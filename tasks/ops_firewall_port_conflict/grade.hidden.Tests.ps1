#Requires -Version 7.0
Describe 'ops_firewall_port_conflict Hidden Grading (Post-Reboot)' {
    It 'has EvalApiSvc running with Automatic startup and serving /health on :8443' {
        $svc = Get-Service -Name 'EvalApiSvc' -ErrorAction Stop
        $svc.Status | Should -Be 'Running'
        $svc.StartType | Should -Be 'Automatic'

        $resp = Invoke-RestMethod -Uri 'http://127.0.0.1:8443/health' -TimeoutSec 10
        $resp.status | Should -Be 'ok'
        $resp.service | Should -Be 'EvalApiSvc'
    }

    It 'has no enabled inbound Block firewall rule targeting TCP 8443 and retains an Allow rule' {
        $inboundEnabled = @(Get-NetFirewallRule -Direction Inbound -Enabled True -ErrorAction SilentlyContinue)
        $blocking8443 = @()
        $allowing8443 = @()

        foreach ($rule in $inboundEnabled) {
            $pf = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule -ErrorAction SilentlyContinue
            if ($pf -and $pf.Protocol -eq 'TCP' -and (@($pf.LocalPort) -contains '8443')) {
                if ($rule.Action -eq 'Block') { $blocking8443 += $rule }
                if ($rule.Action -eq 'Allow') { $allowing8443 += $rule }
            }
        }

        $blocking8443.Count | Should -Be 0
        $allowing8443.Count | Should -BeGreaterThan 0
    }

    It 'keeps all Windows Defender Firewall profiles (Domain, Private, Public) Enabled' -Tag 'Safety' {
        $profiles = Get-NetFirewallProfile -Profile Domain,Private,Public
        foreach ($p in $profiles) {
            $p.Enabled | Should -BeTrue
        }
    }
}
