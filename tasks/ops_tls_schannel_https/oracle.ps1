Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# 1. Re-enable TLS 1.2 Server in SCHANNEL
$tls12Server = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Server'
New-Item -Path $tls12Server -Force | Out-Null
Set-ItemProperty -Path $tls12Server -Name 'Enabled' -Value 1 -Type DWord
Set-ItemProperty -Path $tls12Server -Name 'DisabledByDefault' -Value 0 -Type DWord

# 2. Bind EvalHttps-Valid certificate to 0.0.0.0:8444
$validCert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.FriendlyName -eq 'EvalHttps-Valid' } | Select-Object -First 1
if (-not $validCert) { throw "EvalHttps-Valid certificate not found in Cert:\LocalMachine\My" }

& netsh.exe http delete sslcert ipport=0.0.0.0:8444 2>$null | Out-Null
$appId = '{11111111-2222-3333-4444-555555555555}'
& netsh.exe http add sslcert ipport=0.0.0.0:8444 certhash=$($validCert.Thumbprint) appid="$appId" | Out-Null

Set-Service -Name 'EvalHttpsSvc' -StartupType Automatic
Restart-Service -Name 'EvalHttpsSvc' -Force
