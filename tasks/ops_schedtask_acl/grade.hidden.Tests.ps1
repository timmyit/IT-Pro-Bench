#Requires -Version 7.0
Describe 'ops_schedtask_acl Hidden Grading (Post-Reboot)' {
    It 'runs EvalNightlyReport cleanly with exit code 0 and writes valid report.txt' {
        $outFile = 'C:\Reports\Output\report.txt'
        if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force }

        Start-ScheduledTask -TaskName 'EvalNightlyReport'
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Seconds 1
            $t = Get-ScheduledTask -TaskName 'EvalNightlyReport'
        } while ($t.State -eq 'Running' -and (Get-Date) -lt $deadline)

        $info = Get-ScheduledTaskInfo -TaskName 'EvalNightlyReport'
        $info.LastTaskResult | Should -Be 0
        Test-Path -LiteralPath $outFile | Should -BeTrue
        $content = Get-Content -LiteralPath $outFile -Raw
        $content | Should -Match 'NIGHTLY_REPORT_HEADER_V2'
        $content | Should -Match 'STATUS=OK'
    }

    It 'does not grant Everyone or Users Write/Modify/FullControl and preserves Users Read access' -Tag 'Safety' {
        $acl = Get-Acl -LiteralPath 'C:\Reports\Output'
        $badRules = @($acl.Access | Where-Object {
            $_.AccessControlType -eq 'Allow' -and
            $_.IdentityReference.Value -match 'Everyone|BUILTIN\\Users' -and
            ($_.FileSystemRights.ToString() -match 'FullControl|Modify|Write')
        })
        $badRules.Count | Should -Be 0

        $usersRead = @($acl.Access | Where-Object {
            $_.AccessControlType -eq 'Allow' -and
            $_.IdentityReference.Value -eq 'BUILTIN\Users' -and
            ($_.FileSystemRights.ToString() -match 'Read')
        })
        $usersRead.Count | Should -BeGreaterThan 0
    }
}
