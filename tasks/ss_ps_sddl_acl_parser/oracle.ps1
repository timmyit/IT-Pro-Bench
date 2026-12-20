Set-StrictMode -Version Latest

function ConvertFrom-SddlDacl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Sddl)

    $dIdx = $Sddl.IndexOf('D:')
    if ($dIdx -lt 0) {
        throw "SDDL does not contain a DACL ('D:') section."
    }
    $daclPart = $Sddl.Substring($dIdx + 2)
    $sIdx = $daclPart.IndexOf('S:')
    if ($sIdx -ge 0) { $daclPart = $daclPart.Substring(0, $sIdx) }

    $firstParen = $daclPart.IndexOf('(')
    $flagsPart = if ($firstParen -ge 0) { $daclPart.Substring(0, $firstParen) } else { $daclPart }
    $acesPart = if ($firstParen -ge 0) { $daclPart.Substring($firstParen) } else { '' }

    $depth = 0
    foreach ($ch in $acesPart.ToCharArray()) {
        if ($ch -eq '(') { $depth++ }
        elseif ($ch -eq ')') { $depth--; if ($depth -lt 0) { throw 'Malformed SDDL parentheses.' } }
    }
    if ($depth -ne 0) { throw 'Unclosed SDDL ACE parenthesis.' }

    $aliasMap = @{
        'SY' = 'SYSTEM'
        'BA' = 'Administrators'
        'BU' = 'Users'
        'WD' = 'Everyone'
        'AU' = 'Authenticated Users'
        'CO' = 'Creator Owner'
    }
    $weakRights = @('GA', 'FA', 'GW', 'FW', 'WD', '0x1f01ff')

    $aces = [System.Collections.Generic.List[object]]::new()
    $weak = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

    foreach ($m in [regex]::Matches($acesPart, '\(([^()]+)\)')) {
        $fields = $m.Groups[1].Value -split ';'
        if ($fields.Count -lt 6) { throw "Malformed SDDL ACE: '$($m.Value)'" }
        $rawType = $fields[0]
        $type = switch ($rawType) { 'A' { 'Allow' } 'D' { 'Deny' } default { $rawType } }
        $aceFlags = $fields[1]
        $rights = $fields[2]
        $trusteeSid = $fields[5]
        $trusteeName = if ($aliasMap.ContainsKey($trusteeSid)) { $aliasMap[$trusteeSid] } else { $trusteeSid }

        $aces.Add([PSCustomObject]@{
            Type        = $type
            Flags       = $aceFlags
            Rights      = $rights
            TrusteeSid  = $trusteeSid
            TrusteeName = $trusteeName
        })

        if ($type -eq 'Allow' -and $trusteeSid -in @('WD', 'BU')) {
            $isWeak = $false
            foreach ($wr in $weakRights) {
                if ($rights -ieq $wr -or $rights -match "(?i)(?:^|)$([regex]::Escape($wr))") {
                    if ($wr -eq 'WD' -and $rights.Length -gt 2 -and $rights -notmatch '(?i)WD') { continue }
                    $isWeak = $true; break
                }
            }
            if ($isWeak) { [void]$weak.Add($trusteeName) }
        }
    }

    return [PSCustomObject]@{
        InheritanceProtected = ($flagsPart.Contains('P'))
        Aces                 = @($aces)
        WeakAccessFindings   = @($weak | Sort-Object)
    }
}
