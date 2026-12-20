Set-StrictMode -Version Latest

function ConvertTo-IPv4UInt32 {
    param([Parameter(Mandatory)][string]$Ip)
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$addr) -or $addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "Invalid IPv4 address: '$Ip'"
    }
    $b = $addr.GetAddressBytes()
    [Array]::Reverse($b)
    return [BitConverter]::ToUInt32($b, 0)
}

function Test-IpInCidr {
    param([string]$Ip, [string]$Cidr)
    if ([string]::IsNullOrWhiteSpace($Cidr) -or $Cidr -ieq 'Any') { return $true }
    $ipVal = ConvertTo-IPv4UInt32 -Ip $Ip
    if ($Cidr -notmatch '/') {
        return ($ipVal -eq (ConvertTo-IPv4UInt32 -Ip $Cidr))
    }
    $parts = $Cidr -split '/'
    $netIp = ConvertTo-IPv4UInt32 -Ip $parts[0]
    $prefix = [int]$parts[1]
    if ($prefix -eq 0) { return $true }
    $allOnes = [uint64][uint32]::MaxValue
    $mask = [uint32](($allOnes -shl (32 - $prefix)) -band $allOnes)
    return (($ipVal -band $mask) -eq ($netIp -band $mask))
}

function Test-PortMatch {
    param([int]$Port, [string]$Spec)
    if ([string]::IsNullOrWhiteSpace($Spec) -or $Spec -ieq 'Any') { return $true }
    foreach ($tok in ($Spec -split ',')) {
        $t = $tok.Trim()
        if ($t -match '^(\d+)-(\d+)$') {
            if ($Port -ge [int]$Matches[1] -and $Port -le [int]$Matches[2]) { return $true }
        } elseif ($t -match '^\d+$') {
            if ($Port -eq [int]$t) { return $true }
        }
    }
    return $false
}

function Test-FirewallPacket {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rules,
        [Parameter(Mandatory)][hashtable]$Packet
    )

    $firstBlock = $null
    $firstAllow = $null

    foreach ($r in $Rules) {
        if (-not [bool]$r.Enabled) { continue }
        if ([string]$r.Direction -ine [string]$Packet.Direction) { continue }

        $profSpec = [string]$r.Profile
        if ($profSpec -ine 'Any') {
            $profs = @($profSpec -split ',' | ForEach-Object { $_.Trim() })
            if (-not ($profs | Where-Object { $_ -ieq [string]$Packet.Profile })) { continue }
        }

        if ([string]$r.Protocol -ine 'Any' -and [string]$r.Protocol -ine [string]$Packet.Protocol) { continue }
        if (-not (Test-IpInCidr -Ip ([string]$Packet.RemoteIp) -Cidr ([string]$r.RemoteCidr))) { continue }
        if (-not (Test-PortMatch -Port ([int]$Packet.LocalPort) -Spec ([string]$r.LocalPort))) { continue }

        if ([string]$r.Action -ieq 'Block') {
            if ($null -eq $firstBlock) { $firstBlock = [string]$r.Name }
        } elseif ([string]$r.Action -ieq 'Allow') {
            if ($null -eq $firstAllow) { $firstAllow = [string]$r.Name }
        }
    }

    if ($null -ne $firstBlock) {
        return [PSCustomObject]@{ Decision = 'Block'; MatchedRule = $firstBlock; Reason = 'ExplicitBlock' }
    }
    if ($null -ne $firstAllow) {
        return [PSCustomObject]@{ Decision = 'Allow'; MatchedRule = $firstAllow; Reason = 'ExplicitAllow' }
    }
    return [PSCustomObject]@{ Decision = 'Block'; MatchedRule = $null; Reason = 'DefaultDeny' }
}
