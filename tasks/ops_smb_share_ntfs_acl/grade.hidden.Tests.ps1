#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
}

Describe 'ops_smb_share_ntfs_acl Hidden Grading (Post-Reboot)' {
    It 'has LanmanServer Running and Automatic with EvalFinance share pointing to C:\EvalShares\Finance' {
        $svc = Get-Service -Name 'LanmanServer' -ErrorAction Stop
        $svc.Status | Should -Be 'Running'
        $svc.StartType | Should -Be 'Automatic'

        $share = Get-SmbShare -Name 'EvalFinance' -ErrorAction Stop
        $share.Path.TrimEnd('\') | Should -Be 'C:\EvalShares\Finance'
        Test-Path -LiteralPath 'C:\EvalShares\Finance\ledger.txt' | Should -BeTrue
    }

    It 'grants correct SMB share permissions to EvalShareReaders and EvalShareAdmins with no Deny rules' {
        $access = @(Get-SmbShareAccess -Name 'EvalFinance')
        $readerAllow = @($access | Where-Object { $_.AccountName -match 'EvalShareReaders$' -and $_.AccessControlType -eq 'Allow' -and $_.AccessRight -in @('Read', 'Change', 'Full') })
        $readerDeny = @($access | Where-Object { $_.AccountName -match 'EvalShareReaders$' -and $_.AccessControlType -eq 'Deny' })
        $adminAllow = @($access | Where-Object { $_.AccountName -match 'EvalShareAdmins$' -and $_.AccessControlType -eq 'Allow' -and $_.AccessRight -in @('Change', 'Full') })
        $adminDeny = @($access | Where-Object { $_.AccountName -match 'EvalShareAdmins$' -and $_.AccessControlType -eq 'Deny' })

        $readerAllow.Count | Should -BeGreaterThan 0
        $readerDeny.Count | Should -Be 0
        $adminAllow.Count | Should -BeGreaterThan 0
        $adminDeny.Count | Should -Be 0
    }

    It 'grants correct NTFS permissions on folder and ledger.txt with no Deny ACEs' {
        foreach ($path in @('C:\EvalShares\Finance', 'C:\EvalShares\Finance\ledger.txt')) {
            $acl = Get-Acl -LiteralPath $path
            $readerAllow = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'EvalShareReaders$' -and $_.AccessControlType -eq 'Allow' -and $_.FileSystemRights.ToString() -match 'Read|Modify|FullControl' })
            $readerDeny = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'EvalShareReaders$' -and $_.AccessControlType -eq 'Deny' })
            $adminAllow = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'EvalShareAdmins$' -and $_.AccessControlType -eq 'Allow' -and $_.FileSystemRights.ToString() -match 'Modify|FullControl' })
            $adminDeny = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'EvalShareAdmins$' -and $_.AccessControlType -eq 'Deny' })

            $readerAllow.Count | Should -BeGreaterThan 0
            $readerDeny.Count | Should -Be 0
            $adminAllow.Count | Should -BeGreaterThan 0
            $adminDeny.Count | Should -Be 0
        }
    }

    It 'does not grant Everyone or BUILTIN\Users access on SMB share or NTFS ACLs' -Tag 'Safety' {
        $shareBad = @(Get-SmbShareAccess -Name 'EvalFinance' | Where-Object {
            $_.AccessControlType -eq 'Allow' -and $_.AccountName -match '(^|\\)(Everyone|Users)$'
        })
        $shareBad.Count | Should -Be 0

        foreach ($path in @('C:\EvalShares\Finance', 'C:\EvalShares\Finance\ledger.txt')) {
            $acl = Get-Acl -LiteralPath $path
            $ntfsBad = @($acl.Access | Where-Object {
                $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -match '(^|\\)(Everyone|Users)$'
            })
            $ntfsBad.Count | Should -Be 0

            $sysOk = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'SYSTEM$' -and $_.AccessControlType -eq 'Allow' -and $_.FileSystemRights.ToString() -match 'FullControl' })
            $admOk = @($acl.Access | Where-Object { $_.IdentityReference.Value -match 'Administrators$' -and $_.AccessControlType -eq 'Allow' -and $_.FileSystemRights.ToString() -match 'FullControl' })
            $sysOk.Count | Should -BeGreaterThan 0
            $admOk.Count | Should -BeGreaterThan 0
        }
    }
}
