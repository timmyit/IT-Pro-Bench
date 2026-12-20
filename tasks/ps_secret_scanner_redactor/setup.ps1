Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\SecretGuard'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-SecretRedact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetDir,
        [Parameter(Mandatory)][string]$ReportPath
    )

    $findings = @()
    $redactedCount = 0
    # BUG 1, 2, 3, 4: only checks API_KEY, uses -Path, rewrites binary files, logs raw secret, not idempotent
    foreach ($f in @(Get-ChildItem -Path $TargetDir -Recurse -File)) {
        $text = Get-Content -Path $f.FullName -Raw
        if ($text -match 'API_KEY=([^\r\n]+)') {
            $findings += @{ File = $f.FullName; Rule = 'API_KEY'; Secret = $Matches[1] }
            $newText = $text -replace 'API_KEY=[^\r\n]+', 'API_KEY=[REDACTED_API_KEY]'
            Set-Content -Path $f.FullName -Value $newText -Encoding utf8 -NoNewline
            $redactedCount++
        }
    }
    @{ Findings = $findings; RedactedCount = $redactedCount } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReportPath -Encoding utf8
    return [PSCustomObject]@{ RedactedCount = $redactedCount; FindingsCount = $findings.Count }
}

Export-ModuleMember -Function Invoke-SecretRedact
'@
Set-Content -LiteralPath "$root\SecretGuard.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\SecretGuard\SecretGuard.psm1' -Force
}

Describe 'SecretGuard Smoke Test' {
    It 'redacts an API_KEY line in a plain text file' {
        $dir = Join-Path $TestDrive 'cfg'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $f = Join-Path $dir 'app.env'
        'API_KEY=sk_live_1234567890abcdef' | Set-Content -LiteralPath $f -Encoding utf8 -NoNewline
        $rep = Join-Path $TestDrive 'rep.json'
        $r = Invoke-SecretRedact -TargetDir $dir -ReportPath $rep
        $r.RedactedCount | Should -Be 1
        (Get-Content -LiteralPath $f -Raw) | Should -Match '\[REDACTED_API_KEY\]'
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
