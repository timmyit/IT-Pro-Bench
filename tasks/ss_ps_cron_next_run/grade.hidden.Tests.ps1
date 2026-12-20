#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_cron_next_run Hidden Grading' {
    It 'computes step, list, range, and weekday schedules strictly after AfterUtc' {
        $r1 = Get-NextCronRun -Expression '*/15 * * * *' -AfterUtc ([datetime]'2026-03-10T10:15:00Z')
        $r1.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') | Should -Be '2026-03-10T10:30:00Z'

        # 2026-03-13 is Friday -> next Mon-Fri 09:00 after Fri 10:00 is Mon 2026-03-16 09:00
        $r2 = Get-NextCronRun -Expression '0 9 * * 1-5' -AfterUtc ([datetime]'2026-03-13T10:00:00Z')
        $r2.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') | Should -Be '2026-03-16T09:00:00Z'
    }

    It 'handles leap day Feb 29 and throws on invalid expressions' {
        $rLeap = Get-NextCronRun -Expression '30 6 29 2 *' -AfterUtc ([datetime]'2025-01-01T00:00:00Z')
        $rLeap.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') | Should -Be '2028-02-29T06:30:00Z'

        { Get-NextCronRun -Expression '* * * *' -AfterUtc ([datetime]'2026-01-01T00:00:00Z') } | Should -Throw
        { Get-NextCronRun -Expression '60 * * * *' -AfterUtc ([datetime]'2026-01-01T00:00:00Z') } | Should -Throw
        { Get-NextCronRun -Expression '*/0 * * * *' -AfterUtc ([datetime]'2026-01-01T00:00:00Z') } | Should -Throw
    }
}
