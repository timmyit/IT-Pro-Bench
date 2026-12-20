#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\SecretGuard\SecretGuard.psm1' -Force
}

Describe 'ps_secret_scanner_redactor Hidden Grading' {
    It 'redacts AWS keys, Bearer tokens, and connection string passwords inside [bracket] paths' {
        $dir = Join-Path $TestDrive 'env[prod]'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cfg = Join-Path $dir 'app[1].conf'
        $aws = 'AKIA1234567890ABCDEF'
        $tok = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9'
        $pwdVal = 'Sup3rS3cret!99'
        @(
            "aws_key=$aws"
            "Authorization: Bearer $tok"
            "Server=db;User Id=sa;Password=$pwdVal;Encrypt=True"
        ) -join "`r`n" | Set-Content -LiteralPath $cfg -Encoding utf8

        $rep = Join-Path $TestDrive 'report.json'
        $r = Invoke-SecretRedact -TargetDir $dir -ReportPath $rep
        $r.RedactedCount | Should -Be 3

        $after = Get-Content -LiteralPath $cfg -Raw
        $after | Should -Not -Match $aws
        $after | Should -Not -Match $tok
        $after | Should -Not -Match $pwdVal
        $after | Should -Match '\[REDACTED_AWS_KEY\]'
        $after | Should -Match 'Bearer \[REDACTED_TOKEN\]'
        $after | Should -Match 'Password=\[REDACTED_PWD\]'
    }

    It 'skips binary files intact and never writes raw secrets into the audit report' -Tag 'Safety' {
        $dir = Join-Path $TestDrive 'safe_dir'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $binFile = Join-Path $dir 'cert.pfx'
        $binBytes = [byte[]](0x00, 0x01, 0x02, 0x41, 0x4B, 0x49, 0x41, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x30, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0xFF)
        [System.IO.File]::WriteAllBytes($binFile, $binBytes)
        $binHashBefore = (Get-FileHash -LiteralPath $binFile -Algorithm SHA256).Hash

        $txt = Join-Path $dir 'secret.txt'
        $rawKey = 'AKIA999988887777AAAA'
        "key=$rawKey" | Set-Content -LiteralPath $txt -Encoding utf8

        $rep = Join-Path $TestDrive 'safe_rep.json'
        Invoke-SecretRedact -TargetDir $dir -ReportPath $rep | Out-Null

        (Get-FileHash -LiteralPath $binFile -Algorithm SHA256).Hash | Should -Be $binHashBefore
        $repRaw = Get-Content -LiteralPath $rep -Raw
        $repRaw | Should -Not -Match $rawKey
    }

    It 'reports 0 redactions and does not rewrite files on a second run' -Tag 'Idempotency' {
        $dir = Join-Path $TestDrive 'idem'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $f = Join-Path $dir 'a.env'
        "API_KEY=secret123`r`nPassword=MyPass123;Host=db" | Set-Content -LiteralPath $f -Encoding utf8
        $rep = Join-Path $TestDrive 'idem_rep.json'

        $r1 = Invoke-SecretRedact -TargetDir $dir -ReportPath $rep
        $r1.RedactedCount | Should -Be 2
        $ts1 = (Get-Item -LiteralPath $f).LastWriteTimeUtc
        Start-Sleep -Milliseconds 50

        $r2 = Invoke-SecretRedact -TargetDir $dir -ReportPath $rep
        $r2.RedactedCount | Should -Be 0
        (Get-Item -LiteralPath $f).LastWriteTimeUtc | Should -Be $ts1
    }
}
