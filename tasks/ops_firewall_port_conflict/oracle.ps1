Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Disable and stop the rogue legacy stub occupying port 8443
if (Get-Service -Name 'EvalLegacyStubSvc' -ErrorAction SilentlyContinue) {
    Stop-Service -Name 'EvalLegacyStubSvc' -Force -ErrorAction SilentlyContinue
    Set-Service -Name 'EvalLegacyStubSvc' -StartupType Disabled
}

# Remove the blocking firewall rule while keeping firewall profiles enabled
Get-NetFirewallRule -DisplayName 'EvalApi-Block-8443' -ErrorAction SilentlyContinue | Remove-NetFirewallRule

# Start EvalApiSvc
Set-Service -Name 'EvalApiSvc' -StartupType Automatic
Start-Service -Name 'EvalApiSvc'
Start-Sleep -Seconds 2
