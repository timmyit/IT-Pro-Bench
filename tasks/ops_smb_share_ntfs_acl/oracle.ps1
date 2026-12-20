Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Set-Service -Name 'LanmanServer' -StartupType Automatic
Start-Service -Name 'LanmanServer'

$shareName = 'EvalFinance'
$shareDir = 'C:\EvalShares\Finance'
$ledgerFile = Join-Path $shareDir 'ledger.txt'

Unblock-SmbShareAccess -Name $shareName -AccountName "$env:COMPUTERNAME\EvalShareReaders" -Force -ErrorAction SilentlyContinue | Out-Null
Grant-SmbShareAccess -Name $shareName -AccountName "$env:COMPUTERNAME\EvalShareReaders" -AccessRight Read -Force | Out-Null
Grant-SmbShareAccess -Name $shareName -AccountName "$env:COMPUTERNAME\EvalShareAdmins" -AccessRight Change -Force | Out-Null

$dirAcl = New-Object System.Security.AccessControl.DirectorySecurity
$dirAcl.SetAccessRuleProtection($true, $false)
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\EvalShareReaders", 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\EvalShareAdmins", 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $shareDir -AclObject $dirAcl

$fileAcl = Get-Acl -LiteralPath $ledgerFile
foreach ($denyRule in @($fileAcl.Access | Where-Object { $_.AccessControlType -eq 'Deny' })) {
    [void]$fileAcl.RemoveAccessRule($denyRule)
}
Set-Acl -LiteralPath $ledgerFile -AclObject $fileAcl
