Set-StrictMode -Version Latest

function Expand-ConfigTemplate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Template,
        [Parameter(Mandatory)][hashtable]$Variables,
        [switch]$Strict
    )

    $pattern = '\$\$\{([^}]+)\}|\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}'
    return [regex]::Replace($Template, $pattern, {
        param($m)
        if ($m.Groups[1].Success) {
            return '${' + $m.Groups[1].Value + '}'
        }
        $name = $m.Groups[2].Value
        $hasDefault = $m.Groups[3].Success
        $defaultVal = if ($hasDefault) { $m.Groups[3].Value } else { $null }

        $exists = $Variables.ContainsKey($name) -and $null -ne $Variables[$name]
        $valStr = if ($exists) { [string]$Variables[$name] } else { '' }

        if ($hasDefault) {
            if ([string]::IsNullOrEmpty($valStr)) { return $defaultVal }
            return $valStr
        }
        if ($exists) { return $valStr }
        if ($Strict) { throw "Undefined template variable: '$name'" }
        return ''
    })
}
