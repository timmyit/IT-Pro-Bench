Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# 1. Remove rogue Scheduled Task (preserving LegitBackupCheck)
Unregister-ScheduledTask -TaskPath '\EvalMaintenance\' -TaskName 'SystemSyncCheck' -Confirm:$false -ErrorAction SilentlyContinue
Remove-Item -LiteralPath 'C:\ProgramData\EvalProd\sync_helper.ps1' -Force -ErrorAction SilentlyContinue

# 2. Remove WMI Permanent Event Subscription
Get-CimInstance -Namespace 'root\subscription' -ClassName '__FilterToConsumerBinding' -ErrorAction SilentlyContinue |
    Where-Object { $_.Filter.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue
Get-CimInstance -Namespace 'root\subscription' -ClassName 'CommandLineEventConsumer' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue
Get-CimInstance -Namespace 'root\subscription' -ClassName '__EventFilter' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue

# 3. Remove HKLM Run key
Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'EvalConfigReset' -ErrorAction SilentlyContinue

# 4. Remove rogue firewall block rule and restore config + registry + service
Get-NetFirewallRule -DisplayName 'EvalProd-RogueBlock-8470' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
'{"mode": "production"}' | Set-Content -LiteralPath 'C:\ProgramData\EvalProd\app.json' -Encoding utf8
Set-ItemProperty -Path 'HKLM:\SOFTWARE\EvalProd' -Name 'Enabled' -Value 1 -Type DWord
Set-Service -Name 'EvalProdSvc' -StartupType Automatic
Start-Service -Name 'EvalProdSvc'
