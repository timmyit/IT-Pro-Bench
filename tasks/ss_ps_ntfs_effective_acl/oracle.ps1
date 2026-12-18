Set-StrictMode -Version Latest

function Expand-NtfsRights {
    param([string[]]$Rights)
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in @($Rights)) {
        if ($r -ieq 'FullControl') {
            foreach ($a in @('Read', 'Write', 'Execute', 'Delete')) { [void]$set.Add($a) }
        } elseif ($r -in @('Read', 'Write', 'Execute', 'Delete')) {
            [void]$set.Add($r)
        }
    }
    return @($set)
}

function Get-EffectiveNtfsPermission {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$AclTree,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Principals
    )

    $node = $AclTree | Where-Object { $_.Path -ieq $Path } | Select-Object -First 1
    if (-not $node) { throw "Path '$Path' not found in AclTree." }

    $principalSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $Principals) { [void]$principalSet.Add($p) }

    $expDeny = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $expAllow = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $inhDeny = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $inhAllow = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($ace in @($node.Aces)) {
        if (-not $principalSet.Contains([string]$ace.Identity)) { continue }
        $expanded = Expand-NtfsRights -Rights @($ace.Rights)
        $isInh = [bool]$ace.IsInherited
        $isDeny = ([string]$ace.Type -ieq 'Deny')

        foreach ($right in $expanded) {
            if (-not $isInh -and $isDeny) { [void]$expDeny.Add($right) }
            elseif (-not $isInh -and -not $isDeny) { [void]$expAllow.Add($right) }
            elseif ($isInh -and $isDeny) { [void]$inhDeny.Add($right) }
            else { [void]$inhAllow.Add($right) }
        }
    }

    $atomic = @('Delete', 'Execute', 'Read', 'Write')
    $effective = [System.Collections.Generic.List[string]]::new()
    $denied = [System.Collections.Generic.List[string]]::new()

    foreach ($right in $atomic) {
        if ($expDeny.Contains($right)) {
            $denied.Add($right)
        } elseif ($expAllow.Contains($right)) {
            $effective.Add($right)
        } elseif ($inhDeny.Contains($right)) {
            $denied.Add($right)
        } elseif ($inhAllow.Contains($right)) {
            $effective.Add($right)
        }
    }

    if ($effective.Count -eq 4) {
        $effective.Add('FullControl')
    }

    return [PSCustomObject]@{
        Path              = [string]$node.Path
        EffectiveRights   = @($effective | Sort-Object)
        DeniedRights      = @($denied | Sort-Object)
        BrokenInheritance = [bool]$node.InheritanceDisabled
    }
}

function Find-BrokenInheritanceNodes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$AclTree)
    return @($AclTree | Where-Object { [bool]$_.InheritanceDisabled } | ForEach-Object { [string]$_.Path } | Sort-Object)
}
