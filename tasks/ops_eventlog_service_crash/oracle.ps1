Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$regPath = 'HKLM:\SOFTWARE\EvalCollector'
Set-ItemProperty -Path $regPath -Name 'LogDirectory' -Value 'C:\ProgramData\EvalCollector\Logs' -Type String
Set-ItemProperty -Path $regPath -Name 'MaxBatchSize' -Value 100 -Type DWord

'{"collector_id": "node-01", "enabled": true}' | Set-Content -LiteralPath 'C:\ProgramData\EvalCollector\config.json' -Encoding utf8

Set-Service -Name 'EvalCollectorSvc' -StartupType Automatic
Start-Service -Name 'EvalCollectorSvc'
