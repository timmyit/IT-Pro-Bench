Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Resolve-DhcpHostname {
    param(
        [string]$Ip,
        [DateTime]$UtcTime,
        [object[]]$Leases
    )
    if ([string]::IsNullOrWhiteSpace($Ip)) { return $null }
    foreach ($l in $Leases) {
        if ($l.IpAddress -eq $Ip -and $UtcTime -ge $l.StartUtc -and $UtcTime -le $l.EndUtc) {
            return $l.Hostname
        }
    }
    return $null
}

function Invoke-IncidentCorrelation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SecurityXmlPath,
        [Parameter(Mandatory)][string]$IisLogPath,
        [Parameter(Mandatory)][string]$DhcpCsvPath
    )

    $eventTypeMap = @{
        4624 = 'LogonSuccess'
        4625 = 'LogonFailed'
        4740 = 'AccountLockout'
        4720 = 'AccountCreated'
    }

    $leases = @(Import-Csv -LiteralPath $DhcpCsvPath | ForEach-Object {
        [PSCustomObject]@{
            IpAddress = [string]$_.IpAddress
            Hostname  = [string]$_.Hostname
            StartUtc  = [DateTimeOffset]::Parse($_.LeaseStart, [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
            EndUtc    = [DateTimeOffset]::Parse($_.LeaseEnd, [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        }
    })

    $events = [System.Collections.Generic.List[object]]::new()

    [xml]$doc = Get-Content -LiteralPath $SecurityXmlPath -Raw
    foreach ($ev in @($doc.Events.Event)) {
        $eid = [int]$ev.System.EventID
        if (-not $eventTypeMap.ContainsKey($eid)) { continue }
        $tsUtc = [DateTimeOffset]::Parse([string]$ev.System.TimeCreated.SystemTime, [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        $userNode = @($ev.EventData.Data | Where-Object { $_.Name -eq 'TargetUserName' }) | Select-Object -First 1
        $ipNode = @($ev.EventData.Data | Where-Object { $_.Name -eq 'IpAddress' }) | Select-Object -First 1
        $user = if ($userNode) { [string]$userNode.'#text' } else { $null }
        $ip = if ($ipNode) { [string]$ipNode.'#text' } else { $null }
        $events.Add([PSCustomObject]@{
            TimestampUtc = $tsUtc
            Source       = 'Security'
            EventType    = $eventTypeMap[$eid]
            EventId      = $eid
            User         = $user
            SourceIp     = $ip
            Hostname     = (Resolve-DhcpHostname -Ip $ip -UtcTime $tsUtc -Leases $leases)
            Detail       = "EventID $eid"
        })
    }

    foreach ($line in (Get-Content -LiteralPath $IisLogPath)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
        $parts = $line.Trim() -split '\s+'
        if ($parts.Count -lt 6) { continue }
        $tsUtc = [DateTimeOffset]::Parse("$($parts[0])T$($parts[1])Z", [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
        $ip = $parts[2]
        $events.Add([PSCustomObject]@{
            TimestampUtc = $tsUtc
            Source       = 'IIS'
            EventType    = 'HttpRequest'
            EventId      = [int]$parts[5]
            User         = $null
            SourceIp     = $ip
            Hostname     = (Resolve-DhcpHostname -Ip $ip -UtcTime $tsUtc -Leases $leases)
            Detail       = "$($parts[3]) $($parts[4])"
        })
    }

    return @($events | Sort-Object TimestampUtc)
}

Export-ModuleMember -Function Invoke-IncidentCorrelation
'@
Set-Content -LiteralPath 'C:\work\LogCorrelator\LogCorrelator.psm1' -Value $fixed -Encoding utf8
