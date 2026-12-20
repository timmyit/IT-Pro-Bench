Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Set-IniValue {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Section,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Value
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $Path) {
        foreach ($l in @(Get-Content -LiteralPath $Path)) { $lines.Add([string]$l) }
    }

    $secStart = -1
    $secEnd = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[([^\]]+)\]\s*$') {
            if ($secStart -ge 0) {
                $secEnd = $i
                break
            }
            if ($Matches[1].Trim() -ieq $Section) {
                $secStart = $i
            }
        }
    }

    $changed = $false
    if ($secStart -lt 0) {
        if ($lines.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($lines[$lines.Count - 1])) {
            $lines.Add('')
        }
        $lines.Add("[$Section]")
        $lines.Add("$Key=$Value")
        $changed = $true
    } else {
        $keyIdx = -1
        for ($i = $secStart + 1; $i -lt $secEnd; $i++) {
            if ($lines[$i] -match '^\s*[;#]') { continue }
            if ($lines[$i] -match '^\s*([^=]+?)\s*=\s*(.*)$') {
                if ($Matches[1].Trim() -ieq $Key) {
                    $keyIdx = $i
                    if ($Matches[2] -cne $Value) {
                        $lines[$i] = "$Key=$Value"
                        $changed = $true
                    }
                    break
                }
            }
        }
        if ($keyIdx -lt 0) {
            $insertAt = $secEnd
            while ($insertAt -gt ($secStart + 1) -and [string]::IsNullOrWhiteSpace($lines[$insertAt - 1])) {
                $insertAt--
            }
            $lines.Insert($insertAt, "$Key=$Value")
            $changed = $true
        }
    }

    if ($changed -and $PSCmdlet.ShouldProcess($Path, "Set [$Section] $Key=$Value")) {
        Set-Content -LiteralPath $Path -Value ($lines -join "`r`n") -Encoding utf8
    }

    return [PSCustomObject]@{ Changed = $changed }
}

Export-ModuleMember -Function Set-IniValue
'@
Set-Content -LiteralPath 'C:\work\IniUpdater\IniUpdater.psm1' -Value $fixed -Encoding utf8
