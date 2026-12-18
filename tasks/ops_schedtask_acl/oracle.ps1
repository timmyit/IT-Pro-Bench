Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$outDir = 'C:\Reports\Output'
$acl = Get-Acl -LiteralPath $outDir
$denyRules = @($acl.Access | Where-Object { $_.AccessControlType -eq 'Deny' -and $_.IdentityReference.Value -eq 'NT AUTHORITY\SYSTEM' })
foreach ($r in $denyRules) {
    [void]$acl.RemoveAccessRule($r)
}
Set-Acl -LiteralPath $outDir -AclObject $acl

$action = New-ScheduledTaskAction -Execute 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -Argument '-NoProfile -NonInteractive -File "C:\Reports\Scripts\Generate Report.ps1"' `
    -WorkingDirectory 'C:\Reports\Scripts'
Set-ScheduledTask -TaskName 'EvalNightlyReport' -Action $action | Out-Null

Start-ScheduledTask -TaskName 'EvalNightlyReport'
Start-Sleep -Seconds 3
