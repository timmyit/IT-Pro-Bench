Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$hostsPath = 'C:\Windows\System32\drivers\etc\hosts'
$lines = @(Get-Content -LiteralPath $hostsPath)
$updated = @($lines | ForEach-Object {
    if ($_ -match '\bapp\.eval\.local\b') { '127.0.0.1 app.eval.local' } else { $_ }
})
Set-Content -LiteralPath $hostsPath -Value $updated -Encoding ascii

Set-Service -Name 'EvalLocalWebSvc' -StartupType Automatic
Start-Service -Name 'EvalLocalWebSvc'
