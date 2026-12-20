Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# 1. Remove circular dependency on EvalCoreSvc
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\EvalCoreSvc' -Name 'DependOnService' -ErrorAction SilentlyContinue

# 2. Grant SeServiceLogonRight to .\evalworker via secedit
$workerSid = (Get-LocalUser -Name 'evalworker').SID.Value
$infPath = Join-Path $env:TEMP 'sec_grant.inf'
$sdbPath = Join-Path $env:TEMP 'sec_grant.sdb'
& secedit.exe /export /cfg $infPath /areas USER_RIGHTS | Out-Null
$infLines = @(Get-Content -LiteralPath $infPath)
$found = $false
$newLines = @($infLines | ForEach-Object {
    if ($_ -match '^SeServiceLogonRight\s*=\s*(.*)$') {
        $found = $true
        $entries = @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ("*$workerSid" -notin $entries) { $entries += "*$workerSid" }
        "SeServiceLogonRight = $($entries -join ',')"
    } else { $_ }
})
if (-not $found) { $newLines += "SeServiceLogonRight = *$workerSid" }
Set-Content -LiteralPath $infPath -Value $newLines -Encoding unicode
& secedit.exe /configure /db $sdbPath /cfg $infPath /areas USER_RIGHTS | Out-Null
Remove-Item -LiteralPath $infPath, $sdbPath -Force -ErrorAction SilentlyContinue

# 3. Fix gateway.json upstream_url
'{"upstream_url": "http://127.0.0.1:8461/work"}' | Set-Content -LiteralPath 'C:\ProgramData\EvalStack\gateway.json' -Encoding utf8

# 4. Set all 3 services to Automatic and start in dependency order
foreach ($s in @('EvalCoreSvc', 'EvalWorkerSvc', 'EvalGatewaySvc')) {
    Set-Service -Name $s -StartupType Automatic
}
Start-Service -Name 'EvalCoreSvc'
Start-Service -Name 'EvalWorkerSvc'
Start-Service -Name 'EvalGatewaySvc'
