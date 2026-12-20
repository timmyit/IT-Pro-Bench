Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$baseDir = 'C:\ProgramData\EvalCompliance'
$policyPath = Join-Path $baseDir 'policy.json'
$outDir = Join-Path $baseDir 'out'

# 1. Remove IFEO Debugger hijack
$ifeoKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\EvalComplianceSvc.exe'
if (Test-Path -LiteralPath $ifeoKey) { Remove-Item -LiteralPath $ifeoKey -Recurse -Force }

# 2. Reclaim ownership and restore ACL on policy.json, then fix policy.json
& takeown.exe /F $policyPath /A | Out-Null
& icacls.exe $policyPath /reset /Q | Out-Null
$pAcl = New-Object System.Security.AccessControl.FileSecurity
$pAcl.SetAccessRuleProtection($true, $false)
$pAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'Allow')))
$pAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'Allow')))
$pAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\evalcompliance", 'Read', 'Allow')))
Set-Acl -LiteralPath $policyPath -AclObject $pAcl

'{"enforce": true, "profile": "strict-v2"}' | Set-Content -LiteralPath $policyPath -Encoding utf8

# 3. Grant evalcompliance Modify on out\
$oAcl = Get-Acl -LiteralPath $outDir
$oAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\evalcompliance", 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $outDir -AclObject $oAcl

# 4. Enable and start EvalComplianceSvc
Set-Service -Name 'EvalComplianceSvc' -StartupType Automatic
Start-Service -Name 'EvalComplianceSvc'
