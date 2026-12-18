Set-StrictMode -Version Latest

function Unescape-RegString {
    param([Parameter(Mandatory)][string]$Raw)
    $sb = [System.Text.StringBuilder]::new()
    $i = 0
    while ($i -lt $Raw.Length) {
        if ($Raw[$i] -eq '\' -and ($i + 1) -lt $Raw.Length) {
            $next = $Raw[$i + 1]
            if ($next -eq '\' -or $next -eq '"') {
                [void]$sb.Append($next)
                $i += 2
                continue
            }
        }
        [void]$sb.Append($Raw[$i])
        $i++
    }
    return $sb.ToString()
}

function Apply-RegPolicyText {
    param(
        [Parameter(Mandatory)][hashtable]$Store,
        [Parameter(Mandatory)][string]$Text
    )

    $currentKey = $null
    foreach ($line in ($Text -split '\r?\n')) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        if ($trimmed.StartsWith(';')) { continue }
        if ($trimmed -match '^Windows Registry Editor') { continue }

        if ($trimmed -match '^\[-(.+)\]$') {
            $delKey = $Matches[1].Trim()
            $toDelete = @($Store.Keys | Where-Object { $_ -ieq $delKey -or $_ -ilike "$delKey\*" })
            foreach ($k in $toDelete) { $Store.Remove($k) }
            $currentKey = $null
            continue
        }

        if ($trimmed -match '^\[(.+)\]$') {
            $keyPath = $Matches[1].Trim()
            $existing = $Store.Keys | Where-Object { $_ -ieq $keyPath } | Select-Object -First 1
            if ($existing) {
                $currentKey = $existing
            } else {
                $Store[$keyPath] = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
                $currentKey = $keyPath
            }
            continue
        }

        if ($null -eq $currentKey) { continue }

        $valName = $null
        $valExpr = $null
        if ($trimmed -match '^@=(.*)$') {
            $valName = '@'
            $valExpr = $Matches[1].Trim()
        } elseif ($trimmed -match '^"((?:[^"\\]|\\.)*)"=(.*)$') {
            $valName = Unescape-RegString -Raw $Matches[1]
            $valExpr = $Matches[2].Trim()
        } else {
            continue
        }

        if ($valExpr -eq '-') {
            if ($Store[$currentKey].ContainsKey($valName)) {
                $Store[$currentKey].Remove($valName)
            }
        } elseif ($valExpr -match '^dword:([0-9a-fA-F]{1,8})$') {
            $Store[$currentKey][$valName] = [Convert]::ToUInt32($Matches[1], 16)
        } elseif ($valExpr -match '^"(.*)"$') {
            $Store[$currentKey][$valName] = Unescape-RegString -Raw $Matches[1]
        }
    }
}

function ConvertTo-FlatRegMap {
    param([Parameter(Mandatory)][hashtable]$Store)
    $flat = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $Store.Keys) {
        foreach ($v in $Store[$k].Keys) {
            $flat["$k\$v"] = $Store[$k][$v]
        }
    }
    return $flat
}

function Merge-RegPolicies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$PolicyTexts
    )

    $baseStore = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    $mergedStore = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)

    if ($PolicyTexts.Count -gt 0) {
        Apply-RegPolicyText -Store $baseStore -Text $PolicyTexts[0]
    }
    foreach ($text in $PolicyTexts) {
        Apply-RegPolicyText -Store $mergedStore -Text $text
    }

    $baseFlat = ConvertTo-FlatRegMap -Store $baseStore
    $mergedFlat = ConvertTo-FlatRegMap -Store $mergedStore

    $added = [System.Collections.Generic.List[string]]::new()
    $modified = [System.Collections.Generic.List[string]]::new()
    $removed = [System.Collections.Generic.List[string]]::new()

    foreach ($k in $mergedFlat.Keys) {
        if (-not $baseFlat.ContainsKey($k)) {
            $added.Add($k)
        } elseif ($baseFlat[$k] -ne $mergedFlat[$k] -or $baseFlat[$k].GetType() -ne $mergedFlat[$k].GetType()) {
            $modified.Add($k)
        }
    }
    foreach ($k in $baseFlat.Keys) {
        if (-not $mergedFlat.ContainsKey($k)) {
            $removed.Add($k)
        }
    }

    return [PSCustomObject]@{
        Keys = $mergedStore
        Diff = [PSCustomObject]@{
            Added    = @($added | Sort-Object)
            Modified = @($modified | Sort-Object)
            Removed  = @($removed | Sort-Object)
        }
    }
}
