#Requires -Version 7.0
Describe 'Compare-Results.ps1' {
    BeforeAll {
        $script:CompareScript = Join-Path $PSScriptRoot '..\Compare-Results.ps1'
    }

    It 'renders Core Suite and per-domain Markdown tables with accurate aggregates' {
        $dir = Join-Path $TestDrive 'results_full'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        @(
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; passed = $true; tests_passed = 5; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 0; wall_time_s = 12.0; med_ttft_s = 0.40; completion_tokens = 800 }
            @{ task_id = 'ops_1'; domain = 'windows_ops'; passed = $true; tests_passed = 4; tests_total = 4; safety_violations = 0; idempotent = $true; pssa_errors = 0; wall_time_s = 48.0; med_ttft_s = 0.60; completion_tokens = 1200 }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_a.jsonl') -Encoding utf8

        @(
            # Duplicate task_id: latest row should win
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; passed = $false; tests_passed = 0; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 2; wall_time_s = 99.0; med_ttft_s = 5.0; completion_tokens = 999 }
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; passed = $true; tests_passed = 5; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 0; wall_time_s = 20.0; med_ttft_s = 1.20; completion_tokens = 1500 }
            @{ task_id = 'ops_1'; domain = 'windows_ops'; passed = $false; tests_passed = 3; tests_total = 4; safety_violations = 1; idempotent = $false; pssa_errors = 1; wall_time_s = 100.0; med_ttft_s = 2.00; completion_tokens = 2500 }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_b.jsonl') -Encoding utf8

        $md = & $script:CompareScript -ResultsDir $dir | Out-String
        $md | Should -Match '\| Arm \| Full Pass \| Hidden Tests \| Safety \| Idemp\. \| PSSA Err \| Total Time \| Med TTFT \| Comp\. Tokens \|'
        $md | Should -Match '\| arm_a \| 2/2 \(100%\) \| 9/9 \(100%\) \| 0 viol \| 1/1 \| 0 \| 1\.0m \| 0\.50s \| 2\.0k \|'
        $md | Should -Match '\| arm_b \| 1/2 \(50%\) \| 8/9 \(88\.9%\) \| 1 viol \| 0/1 \| 1 \| 2\.0m \| 1\.60s \| 4\.0k \|'
        $md | Should -Match '## Domain: ps_singleshot'
        $md | Should -Match '## Domain: windows_ops'
    }

    It 'supports -TaskIds matched-subset filtering' {
        $dir = Join-Path $TestDrive 'results_subset'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        @(
            @{ task_id = 't1'; domain = 'windows_ops'; passed = $true; tests_passed = 2; tests_total = 2; safety_violations = 0; idempotent = $null; pssa_errors = 0; wall_time_s = 10.0; med_ttft_s = 0.5; completion_tokens = 500 }
            @{ task_id = 't2'; domain = 'windows_ops'; passed = $false; tests_passed = 0; tests_total = 2; safety_violations = 1; idempotent = $null; pssa_errors = 0; wall_time_s = 10.0; med_ttft_s = 0.5; completion_tokens = 500 }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_x.jsonl') -Encoding utf8

        $md = & $script:CompareScript -ResultsDir $dir -TaskIds @('t1') | Out-String
        $md | Should -Match 'Filtered Suite \(1 tasks\)'
        $md | Should -Match '\| arm_x \| 1/1 \(100%\)'
    }
}
