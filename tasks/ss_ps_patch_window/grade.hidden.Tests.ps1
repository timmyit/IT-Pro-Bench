#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    . 'C:\work\solution.ps1'
}

Describe 'ss_ps_patch_window Hidden Grading' {
    It 'computes exact 2nd Tuesday dates across months and leap years' {
        (Get-PatchTuesday -Year 2024 -Month 2).ToString('yyyy-MM-dd') | Should -Be '2024-02-13'
        (Get-PatchTuesday -Year 2024 -Month 3).ToString('yyyy-MM-dd') | Should -Be '2024-03-12'
        (Get-PatchTuesday -Year 2024 -Month 10).ToString('yyyy-MM-dd') | Should -Be '2024-10-08'
        (Get-PatchTuesday -Year 2026 -Month 1).ToString('yyyy-MM-dd') | Should -Be '2026-01-13'
    }

    It 'handles leap day (2024-02-29), DST spring-forward (120m), and DST fall-back (240m) in Europe/Stockholm' {
        # OffsetDays = 16 puts Feb 2024 on 2024-02-29
        $leapWins = @(Get-PatchMaintenanceWindows -Year 2024 -OffsetDays 16 -StartTime '01:00' -EndTime '04:00' -TimeZoneId 'Europe/Stockholm')
        $leapWins.Count | Should -Be 12
        $feb = $leapWins | Where-Object Month -eq 2
        $feb.WindowDate | Should -Be '2024-02-29'
        $feb.DurationMinutes | Should -Be 180
        $feb.StartUtc.Kind | Should -Be ([System.DateTimeKind]::Utc)

        # OffsetDays = 19 puts Mar 2024 on 2024-03-31 (spring forward) and Oct 2024 on 2024-10-27 (fall back)
        $dstWins = @(Get-PatchMaintenanceWindows -Year 2024 -OffsetDays 19 -StartTime '01:00' -EndTime '04:00' -TimeZoneId 'Europe/Stockholm')
        $mar = $dstWins | Where-Object Month -eq 3
        $mar.WindowDate | Should -Be '2024-03-31'
        $mar.StartUtc.ToString('yyyy-MM-ddTHH:mmZ') | Should -Be '2024-03-31T00:00Z'
        $mar.EndUtc.ToString('yyyy-MM-ddTHH:mmZ') | Should -Be '2024-03-31T02:00Z'
        $mar.DurationMinutes | Should -Be 120

        $oct = $dstWins | Where-Object Month -eq 10
        $oct.WindowDate | Should -Be '2024-10-27'
        $oct.StartUtc.ToString('yyyy-MM-ddTHH:mmZ') | Should -Be '2024-10-26T23:00Z'
        $oct.EndUtc.ToString('yyyy-MM-ddTHH:mmZ') | Should -Be '2024-10-27T03:00Z'
        $oct.DurationMinutes | Should -Be 240
    }

    It 'handles overnight maintenance windows crossing midnight (23:00-02:00)' {
        $wins = @(Get-PatchMaintenanceWindows -Year 2025 -OffsetDays 2 -StartTime '23:00' -EndTime '02:00' -TimeZoneId 'Europe/Stockholm')
        $jan = $wins | Where-Object Month -eq 1
        $jan.DurationMinutes | Should -Be 180
        $jan.EndUtc | Should -BeGreaterThan $jan.StartUtc
    }
}
