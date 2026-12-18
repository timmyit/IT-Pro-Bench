Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalHeartbeatSvc'
$regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$svcName"

Set-ItemProperty -Path $regPath -Name 'ImagePath' -Value '"C:\ProgramData\Eval Svc\svc.exe"'
Remove-ItemProperty -Path $regPath -Name 'DependOnService' -ErrorAction SilentlyContinue
Set-Service -Name $svcName -StartupType Automatic
Start-Service -Name $svcName
Start-Sleep -Seconds 3
