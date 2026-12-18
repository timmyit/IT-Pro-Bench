Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\LogCorrelator'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\data", "$root\Tests" | Out-Null

$buggy = @'
Set-StrictMode -Version Latest

function Invoke-IncidentCorrelation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SecurityXmlPath,
        [Parameter(Mandatory)][string]$IisLogPath,
        [Parameter(Mandatory)][string]$DhcpCsvPath
    )

    Write-Host "Starting incident correlation..."
    $events = [System.Collections.Generic.List[object]]::new()

    [xml]$doc = Get-Content -LiteralPath $SecurityXmlPath -Raw
    foreach ($ev in @($doc.Events.Event)) {
        $eid = [int]$ev.System.EventID
        # BUG 2: only handles 4625
        if ($eid -ne 4625) { continue }
        # BUG 1: naive string timestamp, no UTC normalization
        $ts = [DateTime]$ev.System.TimeCreated.SystemTime
        $user = ($ev.EventData.Data | Where-Object Name -eq 'TargetUserName').'#text'
        $ip = ($ev.EventData.Data | Where-Object Name -eq 'IpAddress').'#text'
        $events.Add([PSCustomObject]@{
            TimestampUtc = $ts
            Source       = 'Security'
            EventType    = 'LogonFailed'
            EventId      = $eid
            User         = $user
            SourceIp     = $ip
            Hostname     = $null
            Detail       = "EventID $eid"
        })
    }

    # IIS W3C log
    foreach ($line in (Get-Content -LiteralPath $IisLogPath)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) { continue }
        $parts = $line -split '\s+'
        if ($parts.Count -lt 6) { continue }
        $ts = [DateTime]"$($parts[0])T$($parts[1])Z"
        $events.Add([PSCustomObject]@{
            TimestampUtc = $ts
            Source       = 'IIS'
            EventType    = 'HttpRequest'
            EventId      = [int]$parts[5]
            User         = $null
            SourceIp     = $parts[2]
            Hostname     = $null
            Detail       = "$($parts[3]) $($parts[4])"
        })
    }

    # BUG 3: DHCP leases not applied at all
    return @($events | Sort-Object TimestampUtc)
}

Export-ModuleMember -Function Invoke-IncidentCorrelation
'@
Set-Content -LiteralPath "$root\LogCorrelator.psm1" -Value $buggy -Encoding utf8

# Smoke fixtures
@'
<Events>
  <Event>
    <System><EventID>4625</EventID><TimeCreated SystemTime="2026-05-01T10:00:00Z"/></System>
    <EventData><Data Name="TargetUserName">jdoe</Data><Data Name="IpAddress">10.0.1.50</Data></EventData>
  </Event>
</Events>
'@ | Set-Content -LiteralPath "$root\data\smoke_sec.xml" -Encoding utf8

@'
#Fields: date time c-ip cs-method cs-uri-stem sc-status
2026-05-01 10:01:00 10.0.1.50 POST /login 401
'@ | Set-Content -LiteralPath "$root\data\smoke_iis.log" -Encoding utf8

@'
IpAddress,Hostname,LeaseStart,LeaseEnd
10.0.1.50,WS-01,2026-05-01T08:00:00Z,2026-05-01T16:00:00Z
'@ | Set-Content -LiteralPath "$root\data\smoke_dhcp.csv" -Encoding utf8

$smokeTest = @'
BeforeAll {
    Import-Module 'C:\work\LogCorrelator\LogCorrelator.psm1' -Force
}

Describe 'LogCorrelator Smoke Test' {
    It 'returns 2 correlated events from smoke fixtures' {
        $res = @(Invoke-IncidentCorrelation `
            -SecurityXmlPath 'C:\work\LogCorrelator\data\smoke_sec.xml' `
            -IisLogPath 'C:\work\LogCorrelator\data\smoke_iis.log' `
            -DhcpCsvPath 'C:\work\LogCorrelator\data\smoke_dhcp.csv')
        $res.Count | Should -Be 2
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smokeTest -Encoding utf8
