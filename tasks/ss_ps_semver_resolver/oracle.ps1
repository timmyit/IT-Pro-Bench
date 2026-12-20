Set-StrictMode -Version Latest

function ConvertFrom-SemVerInternal {
    param([Parameter(Mandatory)][string]$Text)
    if ($Text -notmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$') {
        throw "Invalid SemVer string: '$Text'"
    }
    return [PSCustomObject]@{
        Major = [int]$Matches[1]
        Minor = [int]$Matches[2]
        Patch = [int]$Matches[3]
        Pre   = @(if ($Matches[4]) { $Matches[4] -split '\.' })
    }
}

function Compare-SemVer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VersionA,
        [Parameter(Mandatory)][string]$VersionB
    )
    $a = ConvertFrom-SemVerInternal -Text $VersionA
    $b = ConvertFrom-SemVerInternal -Text $VersionB

    foreach ($prop in @('Major', 'Minor', 'Patch')) {
        if ($a.$prop -lt $b.$prop) { return -1 }
        if ($a.$prop -gt $b.$prop) { return 1 }
    }

    $aHasPre = $a.Pre.Count -gt 0
    $bHasPre = $b.Pre.Count -gt 0
    if (-not $aHasPre -and -not $bHasPre) { return 0 }
    if ($aHasPre -and -not $bHasPre) { return -1 }
    if (-not $aHasPre -and $bHasPre) { return 1 }

    $len = [math]::Min($a.Pre.Count, $b.Pre.Count)
    for ($i = 0; $i -lt $len; $i++) {
        $ia = $a.Pre[$i]; $ib = $b.Pre[$i]
        $aNum = $ia -match '^\d+$'; $bNum = $ib -match '^\d+$'
        if ($aNum -and $bNum) {
            $na = [long]$ia; $nb = [long]$ib
            if ($na -lt $nb) { return -1 }
            if ($na -gt $nb) { return 1 }
        } elseif ($aNum -and -not $bNum) {
            return -1
        } elseif (-not $aNum -and $bNum) {
            return 1
        } else {
            $cmp = [string]::CompareOrdinal($ia, $ib)
            if ($cmp -lt 0) { return -1 }
            if ($cmp -gt 0) { return 1 }
        }
    }
    if ($a.Pre.Count -lt $b.Pre.Count) { return -1 }
    if ($a.Pre.Count -gt $b.Pre.Count) { return 1 }
    return 0
}

function Sort-SemVer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Versions)
    $arr = [System.Collections.Generic.List[string]]::new()
    foreach ($v in $Versions) { [void](ConvertFrom-SemVerInternal -Text $v); $arr.Add($v) }
    $arr.Sort([System.Comparison[string]]{ param($x, $y) Compare-SemVer -VersionA $x -VersionB $y })
    return @($arr)
}

function Test-SemVerRange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][string]$Range
    )
    [void](ConvertFrom-SemVerInternal -Text $Version)
    $clauses = @($Range.Trim() -split '\s+' | Where-Object { $_ })
    foreach ($cl in $clauses) {
        if ($cl.StartsWith('^')) {
            $baseStr = $cl.Substring(1)
            $b = ConvertFrom-SemVerInternal -Text $baseStr
            $upper = if ($b.Major -gt 0) { "$($b.Major + 1).0.0" }
                     elseif ($b.Minor -gt 0) { "0.$($b.Minor + 1).0" }
                     else { "0.0.$($b.Patch + 1)" }
            if ((Compare-SemVer $Version $baseStr) -lt 0) { return $false }
            if ((Compare-SemVer $Version $upper) -ge 0) { return $false }
        } elseif ($cl -match '^(>=|<=|>|<|=)(.+)$') {
            $op = $Matches[1]; $rhs = $Matches[2]
            $c = Compare-SemVer -VersionA $Version -VersionB $rhs
            $ok = switch ($op) {
                '>=' { $c -ge 0 }
                '<=' { $c -le 0 }
                '>'  { $c -gt 0 }
                '<'  { $c -lt 0 }
                '='  { $c -eq 0 }
            }
            if (-not $ok) { return $false }
        } else {
            if ((Compare-SemVer -VersionA $Version -VersionB $cl) -ne 0) { return $false }
        }
    }
    return $true
}
