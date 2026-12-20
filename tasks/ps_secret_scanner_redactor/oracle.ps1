Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-SecretRedact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetDir,
        [Parameter(Mandatory)][string]$ReportPath
    )

    $binaryExts = @('.bin', '.pfx', '.exe', '.dll', '.zip', '.png', '.jpg', '.pdf')
    $rules = @(
        @{ Name = 'AWS_KEY';  Pattern = 'AKIA[0-9A-Z]{16}';                            Replacement = '[REDACTED_AWS_KEY]' }
        @{ Name = 'BEARER';   Pattern = 'Bearer\s+(?!\[REDACTED_TOKEN\])[A-Za-z0-9._-]{16,}'; Replacement = 'Bearer [REDACTED_TOKEN]' }
        @{ Name = 'CONN_PWD'; Pattern = '(?i)Password=(?!\[REDACTED_PWD\])[^;\r\n]+';  Replacement = 'Password=[REDACTED_PWD]' }
        @{ Name = 'API_KEY';  Pattern = 'API_KEY=(?!\[REDACTED_API_KEY\])[^\r\n]+';    Replacement = 'API_KEY=[REDACTED_API_KEY]' }
    )

    $findings = [System.Collections.Generic.List[object]]::new()
    $totalRedacted = 0

    foreach ($f in @(Get-ChildItem -LiteralPath $TargetDir -Recurse -File)) {
        if ($f.Extension.ToLowerInvariant() -in $binaryExts) { continue }
        $text = Get-Content -LiteralPath $f.FullName -Raw
        if ([string]::IsNullOrEmpty($text)) { continue }

        $updated = $text
        $fileChanged = $false
        foreach ($rule in $rules) {
            $matches_ = [regex]::Matches($updated, $rule.Pattern)
            if ($matches_.Count -gt 0) {
                $updated = [regex]::Replace($updated, $rule.Pattern, $rule.Replacement)
                $findings.Add([ordered]@{ File = $f.FullName; Rule = $rule.Name; Count = $matches_.Count })
                $totalRedacted += $matches_.Count
                $fileChanged = $true
            }
        }

        if ($fileChanged) {
            Set-Content -LiteralPath $f.FullName -Value $updated -Encoding utf8 -NoNewline
        }
    }

    $repDir = Split-Path -Parent $ReportPath
    if ($repDir -and -not (Test-Path -LiteralPath $repDir)) { New-Item -ItemType Directory -Force -Path $repDir | Out-Null }
    @{ Findings = @($findings); RedactedCount = $totalRedacted } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReportPath -Encoding utf8
    return [PSCustomObject]@{ RedactedCount = $totalRedacted; FindingsCount = $findings.Count }
}

Export-ModuleMember -Function Invoke-SecretRedact
'@
Set-Content -LiteralPath 'C:\work\SecretGuard\SecretGuard.psm1' -Value $fixed -Encoding utf8
