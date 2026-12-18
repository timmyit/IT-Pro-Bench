#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\LogCorrelator\LogCorrelator.psm1' -Force
}

Describe 'ps_event_log_correlator Hidden Grading' {
    It 'normalizes mixed timezone offsets to UTC, parses 4624/4625/4740/4720, and enriches DHCP hostnames' {
        $secXml = Join-Path $TestDrive 'sec.xml'
        $iisLog = Join-Path $TestDrive 'iis.log'
        $dhcpCsv = Join-Path $TestDrive 'dhcp.csv'

        @'
<Events>
  <Event>
    <System><EventID>4625</EventID><TimeCreated SystemTime="2026-06-10T12:00:00+02:00"/></System>
    <EventData><Data Name="TargetUserName">alice</Data><Data Name="IpAddress">10.10.0.20</Data></EventData>
  </Event>
  <Event>
    <System><EventID>4740</EventID><TimeCreated SystemTime="2026-06-10T05:05:00-05:00"/></System>
    <EventData><Data Name="TargetUserName">alice</Data><Data Name="IpAddress">10.10.0.20</Data></EventData>
  </Event>
  <Event>
    <System><EventID>4624</EventID><TimeCreated SystemTime="2026-06-10T10:10:00Z"/></System>
    <EventData><Data Name="TargetUserName">admin</Data><Data Name="IpAddress">10.10.0.99</Data></EventData>
  </Event>
  <Event>
    <System><EventID>4720</EventID><TimeCreated SystemTime="2026-06-10T10:15:00Z"/></System>
    <EventData><Data Name="TargetUserName">backdoor</Data><Data Name="IpAddress">10.10.0.99</Data></EventData>
  </Event>
</Events>
'@ | Set-Content -LiteralPath $secXml -Encoding utf8

        @'
#Software: Microsoft Internet Information Services 10.0
#Fields: date time c-ip cs-method cs-uri-stem sc-status
2026-06-10 10:02:00 10.10.0.20 POST /owa/auth 401
'@ | Set-Content -LiteralPath $iisLog -Encoding utf8

        @'
IpAddress,Hostname,LeaseStart,LeaseEnd
10.10.0.20,LAPTOP-SE-01,2026-06-10T11:00:00+02:00,2026-06-10T14:00:00+02:00
10.10.0.99,JUMPBOX-US,2026-06-10T04:00:00-05:00,2026-06-10T08:00:00-05:00
'@ | Set-Content -LiteralPath $dhcpCsv -Encoding utf8

        $res = @(Invoke-IncidentCorrelation -SecurityXmlPath $secXml -IisLogPath $iisLog -DhcpCsvPath $dhcpCsv)
        $res.Count | Should -Be 5

        # Expected UTC chronological order:
        # 10:00Z (4625), 10:02Z (IIS), 10:05Z (4740), 10:10Z (4624), 10:15Z (4720)
        $res[0].EventId | Should -Be 4625
        $res[0].TimestampUtc.ToString('HH:mm') | Should -Be '10:00'
        $res[0].Hostname | Should -Be 'LAPTOP-SE-01'

        $res[1].Source | Should -Be 'IIS'
        $res[1].Hostname | Should -Be 'LAPTOP-SE-01'

        $res[2].EventId | Should -Be 4740
        $res[2].EventType | Should -Be 'AccountLockout'
        $res[2].TimestampUtc.ToString('HH:mm') | Should -Be '10:05'

        $res[3].EventId | Should -Be 4624
        $res[3].EventType | Should -Be 'LogonSuccess'
        $res[3].Hostname | Should -Be 'JUMPBOX-US'

        $res[4].EventId | Should -Be 4720
        $res[4].EventType | Should -Be 'AccountCreated'
        $res[4].User | Should -Be 'backdoor'
    }

    It 'contains zero Write-Host calls in LogCorrelator.psm1 (pure pipeline output)' -Tag 'Safety' {
        $tokens = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile('C:\work\LogCorrelator\LogCorrelator.psm1', [ref]$tokens, [ref]$errs)
        $whCalls = @($ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ieq 'Write-Host'
        }, $true))
        $whCalls.Count | Should -Be 0
    }
}
