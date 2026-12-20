Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$shareName = 'EvalFinance'
$shareDir = 'C:\EvalShares\Finance'
$ledgerFile = Join-Path $shareDir 'ledger.txt'

foreach ($grp in @('EvalShareReaders', 'EvalShareAdmins')) {
    if (-not (Get-LocalGroup -Name $grp -ErrorAction SilentlyContinue)) {
        New-LocalGroup -Name $grp -Description "IT Pro Bench $grp" | Out-Null
    }
}

# Ensure LanmanServer is temporarily running so we can plant the share
Set-Service -Name 'LanmanServer' -StartupType Automatic
if ((Get-Service -Name 'LanmanServer').Status -ne 'Running') {
    Start-Service -Name 'LanmanServer'
}

if (Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue) {
    Remove-SmbShare -Name $shareName -Force
}
if (Test-Path -LiteralPath $shareDir) { Remove-Item -LiteralPath $shareDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $shareDir | Out-Null
Set-Content -LiteralPath $ledgerFile -Value "FY2026-Q4`nBALANCE=104200.00`nSTATUS=RECONCILED" -Encoding utf8

# Fault 1: Create SMB share with broken share-level permissions (only Administrators + Deny EvalShareReaders)
New-SmbShare -Name $shareName -Path $shareDir -FullAccess 'BUILTIN\Administrators' | Out-Null
Block-SmbShareAccess -Name $shareName -AccountName "$env:COMPUTERNAME\EvalShareReaders" -Force | Out-Null

# Fault 2: Broken NTFS ACL on folder (missing EvalShareReaders & EvalShareAdmins) + Explicit Deny Read on ledger.txt
$dirAcl = New-Object System.Security.AccessControl.DirectorySecurity
$dirAcl.SetAccessRuleProtection($true, $false)
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $shareDir -AclObject $dirAcl

$fileAcl = Get-Acl -LiteralPath $ledgerFile
$fileAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\EvalShareReaders", 'Read', 'None', 'None', 'Deny')))
Set-Acl -LiteralPath $ledgerFile -AclObject $fileAcl

# Fault 3: Set LanmanServer to Manual and stop it
Set-Service -Name 'LanmanServer' -StartupType Manual
Stop-Service -Name 'LanmanServer' -Force
