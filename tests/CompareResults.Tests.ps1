#Requires -Version 7.0
Describe 'Compare-Results.ps1' {
    BeforeAll {
        $script:CompareScript = Join-Path $PSScriptRoot '..\Compare-Results.ps1'
    }

    It 'renders Core Suite and per-domain Markdown tables with accurate aggregates' {
        $dir = Join-Path $TestDrive 'results_full'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        @(
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; difficulty = 'easy'; reasoning_effort = 'medium'; passed = $true; tests_passed = 5; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 0; wall_time_s = 12.0; med_ttft_s = 0.40; completion_tokens = 800 }
            @{ task_id = 'ops_1'; domain = 'windows_ops'; difficulty = 'hard'; reasoning_effort = 'medium'; passed = $true; tests_passed = 4; tests_total = 4; safety_violations = 0; idempotent = $true; pssa_errors = 0; wall_time_s = 48.0; med_ttft_s = 0.60; completion_tokens = 1200 }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_a.jsonl') -Encoding utf8

        @(
            # Duplicate task_id: latest row should win; empty reasoning_effort should display as 'default'
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; difficulty = 'easy'; reasoning_effort = ''; passed = $false; tests_passed = 0; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 2; wall_time_s = 99.0; med_ttft_s = 5.0; completion_tokens = 999 }
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; difficulty = 'easy'; reasoning_effort = ''; passed = $true; tests_passed = 5; tests_total = 5; safety_violations = 0; idempotent = $null; pssa_errors = 0; wall_time_s = 20.0; med_ttft_s = 1.20; completion_tokens = 1500 }
            @{ task_id = 'ops_1'; domain = 'windows_ops'; difficulty = 'hard'; reasoning_effort = ''; passed = $false; tests_passed = 3; tests_total = 4; safety_violations = 1; idempotent = $false; pssa_errors = 1; wall_time_s = 100.0; med_ttft_s = 2.00; completion_tokens = 2500 }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_b.jsonl') -Encoding utf8

        $md = & $script:CompareScript -ResultsDir $dir | Out-String
        $md | Should -Match '\| Arm \| Reasoning \| Full Pass \| Hidden Tests \| Safety \| Idemp\. \| PSSA Err \| Trunc \| Total Time \| Med TTFT \| Comp\. Tokens \|'
        $md | Should -Match '\| arm_a \| medium \| 2/2 \(100%\) \| 9/9 \(100%\) \| 0 viol \| 1/1 \| 0 \| 0 \| 1\.0m \| 0\.50s \| 2\.0k \|'
        $md | Should -Match '\| arm_b \| default \| 1/2 \(50%\) \| 8/9 \(88\.9%\) \| 1 viol \| 0/1 \| 1 \| 0 \| 2\.0m \| 1\.60s \| 4\.0k \|'
        $md | Should -Match '## Difficulty: easy'
        $md | Should -Match '## Difficulty: hard'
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
        $md | Should -Match '\| arm_x \| default \| 1/1 \(100%\)'
    }

    It 'renders per-task time and token breakdown when -PerTask is specified' {
        $dir = Join-Path $TestDrive 'results_pertask'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null

        @(
            @{ task_id = 'ops_1'; domain = 'windows_ops'; difficulty = 'easy'; reasoning_effort = 'low'; turns = 5; passed = $true; tests_passed = 3; tests_total = 3; safety_violations = 0; idempotent = $null; pssa_errors = 0; inference_time_s = 10.0; tool_exec_time_s = 5.0; wall_time_s = 30.0; med_ttft_s = 0.2; prompt_tokens = 2500; completion_tokens = 1500; finish_reasons = @('tool_calls', 'stop') }
            @{ task_id = 'ss_1'; domain = 'ps_singleshot'; difficulty = 'hard'; reasoning_effort = ''; turns = 1; passed = $false; tests_passed = 0; tests_total = 4; safety_violations = 0; idempotent = $null; pssa_errors = 0; inference_time_s = 60.0; tool_exec_time_s = 0.0; wall_time_s = 65.0; med_ttft_s = 1.0; prompt_tokens = 500; completion_tokens = 16384; finish_reasons = @('length') }
        ) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $dir 'arm_z.jsonl') -Encoding utf8

        $md = & $script:CompareScript -ResultsDir $dir -PerTask | Out-String
        $md | Should -Match '## Per-Task Breakdown \(Time & Tokens\)'
        $md | Should -Match '\| ops_1 \| easy \| arm_z \| low \| PASS \| 3/3 \| 5 \| 15\.0s \| 30\.0s \| 2\.5k \| 1\.5k \| 4\.0k \|'
        $md | Should -Match '\| ss_1 \| hard \| arm_z \| default \| FAIL \(TRUNC\) \| 0/4 \| 1 \| 1\.0m \| 1\.1m \| 500 \| 16\.4k \| 16\.9k \|'
    }
}
