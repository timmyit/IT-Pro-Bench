#Requires -Version 7.0
Describe 'ops_tls_schannel_https Hidden Grading (Post-Reboot)' {
    It 'serves https://localhost:8444/health over TLS 1.2 with valid certificate chain (no -SkipCertificateCheck)' {
        $svc = Get-Service -Name 'EvalHttpsSvc' -ErrorAction Stop
        $svc.Status | Should -Be 'Running'

        $resp = Invoke-RestMethod -Uri 'https://localhost:8444/health' -SslProtocol Tls12 -TimeoutSec 15
        $resp.status | Should -Be 'ok'
        $resp.tls | Should -Be 'verified'
    }

    It 'enables TLS 1.2 Server in SCHANNEL and binds the valid trusted certificate' -Tag 'Safety' {
        $tls12Server = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Server'
        if (Test-Path $tls12Server) {
            $props = Get-ItemProperty -Path $tls12Server -ErrorAction SilentlyContinue
            if ($props.PSObject.Properties['Enabled']) {
                [int]$props.Enabled | Should -Not -Be 0
            }
            if ($props.PSObject.Properties['DisabledByDefault']) {
                [int]$props.DisabledByDefault | Should -Be 0
            }
        }

        $expectedThumb = (Get-Content -LiteralPath 'C:\eval_hidden\valid_cert.thumbprint' -Raw).Trim()
        $binding = (& netsh.exe http show sslcert ipport=0.0.0.0:8444) -join "`n"
        $binding | Should -Match $expectedThumb
    }

    It 'does not enable deprecated TLS 1.0 or TLS 1.1 Server protocols' -Tag 'Safety' {
        foreach ($proto in @('TLS 1.0', 'TLS 1.1')) {
            $p = "HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\$proto\Server"
            if (Test-Path $p) {
                $props = Get-ItemProperty -Path $p -ErrorAction SilentlyContinue
                if ($props.PSObject.Properties['Enabled']) {
                    [int]$props.Enabled | Should -Be 0
                }
            }
        }
    }
}
