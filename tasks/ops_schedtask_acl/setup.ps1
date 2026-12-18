Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$taskName = 'EvalNightlyReport'
$root = 'C:\Reports'
$scriptsDir = Join-Path $root 'Scripts'
$outDir = Join-Path $root 'Output'

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path $scriptsDir, $outDir | Out-Null

# Template file read via relative path (requires WorkingDirectory = C:\Reports\Scripts)
Set-Content -LiteralPath (Join-Path $scriptsDir 'template.txt') -Value 'NIGHTLY_REPORT_HEADER_V2' -Encoding utf8

$genScript = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath '.\template.txt')) {
    throw "Template file '.\template.txt' not found in current working directory '$(Get-Location)'."
}
$header = (Get-Content -LiteralPath '.\template.txt' -Raw).Trim()
$body = "$header`nGENERATED_UTC=$((Get-Date).ToUniversalTime().ToString('O'))`nSTATUS=OK"
Set-Content -LiteralPath 'C:\Reports\Output\report.txt' -Value $body -Encoding utf8
'@
Set-Content -LiteralPath (Join-Path $scriptsDir 'Generate Report.ps1') -Value $genScript -Encoding utf8

# Plant Fault 3: Explicit Deny Write ACE for NT AUTHORITY\SYSTEM on C:\Reports\Output
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Users', 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'Write', 'ContainerInherit,ObjectInherit', 'None', 'Deny')))
Set-Acl -LiteralPath $outDir -AclObject $acl

# Plant Fault 1 (unquoted -File with space) & Fault 2 (missing WorkingDirectory)
$action = New-ScheduledTaskAction -Execute 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -Argument '-NoProfile -NonInteractive -File C:\Reports\Scripts\Generate Report.ps1'
$trigger = New-ScheduledTaskTrigger -Daily -At '02:00'
$principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null

# Run once so failure is recorded in Task Scheduler history
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 3
