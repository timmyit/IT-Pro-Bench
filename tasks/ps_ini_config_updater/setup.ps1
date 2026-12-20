Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\IniUpdater'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Set-IniValue {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Section,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Value
    )

    # BUG 1, 2, 3, 4: rewrites entire file dropping comments/other sections, ignores -WhatIf, always writes
    $content = "[${Section}]`r`n${Key}=${Value}`r`n"
    Set-Content -LiteralPath $Path -Value $content -Encoding utf8 -NoNewline
    return [PSCustomObject]@{ Changed = $true }
}

Export-ModuleMember -Function Set-IniValue
'@
Set-Content -LiteralPath "$root\IniUpdater.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\IniUpdater\IniUpdater.psm1' -Force
}

Describe 'IniUpdater Smoke Test' {
    It 'updates an existing key in a single-section INI' {
        $f = Join-Path $TestDrive 'app.ini'
        "[Main]`r`nPort=8080`r`n" | Set-Content -LiteralPath $f -Encoding utf8 -NoNewline
        $r = Set-IniValue -Path $f -Section 'Main' -Key 'Port' -Value '9090'
        $r.Changed | Should -BeTrue
        (Get-Content -LiteralPath $f -Raw) | Should -Match 'Port=9090'
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
