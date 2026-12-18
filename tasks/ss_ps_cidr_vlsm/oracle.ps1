Set-StrictMode -Version Latest

function ConvertTo-UInt32IP {
    param([Parameter(Mandatory)][string]$IpText)
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($IpText, [ref]$parsed) -or $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "Invalid IPv4 address: '$IpText'"
    }
    $bytes = $parsed.GetAddressBytes()
    [Array]::Reverse($bytes)
    return [BitConverter]::ToUInt32($bytes, 0)
}

function ConvertFrom-UInt32IP {
    param([Parameter(Mandatory)][uint32]$Value)
    $bytes = [BitConverter]::GetBytes($Value)
    [Array]::Reverse($bytes)
    return ([System.Net.IPAddress]::new($bytes)).IPAddressToString
}

function ConvertTo-MaskUInt32 {
    param([Parameter(Mandatory)][int]$PrefixLength)
    if ($PrefixLength -lt 0 -or $PrefixLength -gt 32) {
        throw "Invalid prefix length: $PrefixLength"
    }
    if ($PrefixLength -eq 0) { return [uint32]0 }
    $allOnes = [uint64][uint32]::MaxValue
    return [uint32](($allOnes -shl (32 - $PrefixLength)) -band $allOnes)
}

function Split-CidrInternal {
    param([Parameter(Mandatory)][string]$Cidr)
    if ($Cidr -notmatch '^([^/]+)/(\d{1,2})$') {
        throw "Invalid CIDR format: '$Cidr'"
    }
    $ipVal = ConvertTo-UInt32IP -IpText $Matches[1]
    $prefix = [int]$Matches[2]
    $mask = ConvertTo-MaskUInt32 -PrefixLength $prefix
    $net = [uint32]($ipVal -band $mask)
    $invMask = [uint32](([uint64][uint32]::MaxValue) -bxor [uint64]$mask)
    $bcast = [uint32]($net -bor $invMask)
    return [PSCustomObject]@{
        NetworkVal   = $net
        BroadcastVal = $bcast
        MaskVal      = $mask
        PrefixLength = $prefix
    }
}

function Get-SubnetInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Cidr)

    $s = Split-CidrInternal -Cidr $Cidr
    $total = [uint64]1 -shl (32 - $s.PrefixLength)

    if ($s.PrefixLength -eq 32) {
        $usable = [uint64]1
        $first = $s.NetworkVal
        $last = $s.NetworkVal
    } elseif ($s.PrefixLength -eq 31) {
        $usable = [uint64]2
        $first = $s.NetworkVal
        $last = $s.BroadcastVal
    } else {
        $usable = $total - [uint64]2
        $first = [uint32]($s.NetworkVal + 1)
        $last = [uint32]($s.BroadcastVal - 1)
    }

    $netStr = ConvertFrom-UInt32IP -Value $s.NetworkVal
    return [PSCustomObject]@{
        Cidr           = "$netStr/$($s.PrefixLength)"
        Network        = $netStr
        Broadcast      = ConvertFrom-UInt32IP -Value $s.BroadcastVal
        Netmask        = ConvertFrom-UInt32IP -Value $s.MaskVal
        PrefixLength   = $s.PrefixLength
        TotalAddresses = $total
        UsableHosts    = $usable
        FirstUsable    = ConvertFrom-UInt32IP -Value $first
        LastUsable     = ConvertFrom-UInt32IP -Value $last
    }
}

function Test-CidrOverlap {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CidrA,
        [Parameter(Mandatory)][string]$CidrB
    )
    $a = Split-CidrInternal -Cidr $CidrA
    $b = Split-CidrInternal -Cidr $CidrB
    return ($a.NetworkVal -le $b.BroadcastVal) -and ($b.NetworkVal -le $a.BroadcastVal)
}

function Split-VlsmBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Supernet,
        [Parameter(Mandatory)][int[]]$HostCounts
    )
    $sup = Split-CidrInternal -Cidr $Supernet
    $supEnd = [uint64]$sup.BroadcastVal

    foreach ($hc in $HostCounts) {
        if ($hc -lt 1) { throw "Host count must be >= 1 (got $hc)." }
    }

    $sortedReqs = @($HostCounts | Sort-Object -Descending)
    $cursor = [uint64]$sup.NetworkVal
    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($req in $sortedReqs) {
        $prefix = if ($req -le 1) {
            32
        } elseif ($req -eq 2) {
            31
        } else {
            $p = 30
            while ($p -ge 0 -and (([uint64]1 -shl (32 - $p)) - [uint64]2) -lt [uint64]$req) {
                $p--
            }
            $p
        }

        if ($prefix -lt $sup.PrefixLength) {
            throw "Requested block (/$prefix for $req hosts) exceeds supernet '$Supernet'."
        }

        $blockSize = [uint64]1 -shl (32 - $prefix)
        $rem = $cursor % $blockSize
        if ($rem -ne 0) {
            $cursor += ($blockSize - $rem)
        }
        $blockEnd = $cursor + $blockSize - [uint64]1
        if ($blockEnd -gt $supEnd) {
            throw "Supernet '$Supernet' exhausted while allocating /$prefix for $req hosts."
        }

        $netStr = ConvertFrom-UInt32IP -Value ([uint32]$cursor)
        $usable = if ($prefix -eq 32) { [uint64]1 } elseif ($prefix -eq 31) { [uint64]2 } else { $blockSize - [uint64]2 }
        $results.Add([PSCustomObject]@{
            Cidr           = "$netStr/$prefix"
            Network        = $netStr
            NetworkVal     = $cursor
            PrefixLength   = $prefix
            RequestedHosts = $req
            UsableHosts    = $usable
        })
        $cursor = $blockEnd + [uint64]1
    }

    return @($results | Sort-Object NetworkVal | Select-Object Cidr, Network, PrefixLength, RequestedHosts, UsableHosts)
}

function Get-Supernet {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Cidrs)

    if (-not $Cidrs -or $Cidrs.Count -eq 0) {
        throw "Cidrs list cannot be empty."
    }

    $minIp = [uint32]::MaxValue
    $maxIp = [uint32]0
    foreach ($c in $Cidrs) {
        $s = Split-CidrInternal -Cidr $c
        if ($s.NetworkVal -lt $minIp) { $minIp = $s.NetworkVal }
        if ($s.BroadcastVal -gt $maxIp) { $maxIp = $s.BroadcastVal }
    }

    $diff = [uint32]($minIp -bxor $maxIp)
    $prefix = 32
    while ($diff -gt 0) {
        $diff = [uint32]($diff -shr 1)
        $prefix--
    }

    $mask = ConvertTo-MaskUInt32 -PrefixLength $prefix
    $net = [uint32]($minIp -band $mask)
    return "$(ConvertFrom-UInt32IP -Value $net)/$prefix"
}
