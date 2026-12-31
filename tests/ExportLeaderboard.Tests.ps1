#Requires -Version 7.0
Describe 'Export-Leaderboard.ps1' {
    BeforeAll {
        $script:ExportScript = Join-Path $PSScriptRoot '..\Export-Leaderboard.ps1'
        $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("itops_lb_" + [guid]::NewGuid().ToString('N'))
        $script:ResDir = Join-Path $script:TempRoot 'results'
        $script:TasksDir = Join-Path $script:TempRoot 'tasks'
        $script:ModelsFile = Join-Path $script:TempRoot 'models.json'
        $script:OutFile = Join-Path $script:TempRoot 'leaderboard.json'
        New-Item -ItemType Directory -Force -Path $script:ResDir, (Join-Path $script:TasksDir 't1'), (Join-Path $script:TasksDir 't2') | Out-Null

        @{ id = 't1'; domain = 'windows_ops'; kind = 'agentic_ops'; difficulty = 'hard' } | ConvertTo-Json | Set-Content (Join-Path $script:TasksDir 't1\task.json') -Encoding utf8
        @{ id = 't2'; domain = 'ps_singleshot'; kind = 'singleshot_ps'; difficulty = 'easy' } | ConvertTo-Json | Set-Content (Join-Path $script:TasksDir 't2\task.json') -Encoding utf8

        @{
            suite    = @{ name = 'ITOps-2' }
            test_rig = @{ summary = 'Test Rig' }
            models   = @(
                @{
                    id           = 'local_m'
                    display_name = 'Local M'
                    provider     = 'Local'
                    deployment   = 'local'
                    publish      = $true
                    disk_gb      = 32
                    added_at     = '2026-12-30'
                    notes        = 'Verified on local llama.cpp server.'
                    arms         = @('local_m_low', 'local_m_med')
                }
                @{
                    id           = 'cloud_m'
                    display_name = 'Cloud M'
                    provider     = 'Cloud'
                    deployment   = 'cloud'
                    publish      = $true
                    arms         = @('cloud_m')
                }
                @{
                    id           = 'private_m'
                    display_name = 'Private M'
                    provider     = 'Internal'
                    deployment   = 'local'
                    publish      = $false
                    arms         = @('private_m')
                }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $script:ModelsFile -Encoding utf8

        # local_m_low: 2/2 pass (best run)
        @(
            '{"task_id":"t1","domain":"windows_ops","difficulty":"hard","base_url":"http://192.168.1.99:8084/v1","reasoning_effort":"low","passed":true,"tests_passed":4,"tests_total":4,"safety_violations":0,"idempotent":true,"pssa_errors":0,"inference_time_s":10.0,"tool_exec_time_s":2.0,"med_ttft_s":1.0,"prompt_tokens":500,"completion_tokens":200,"cached_tokens":0,"turns":3,"finish_reasons":["stop"]}'
            '{"task_id":"t2","domain":"ps_singleshot","difficulty":"easy","base_url":"http://192.168.1.99:8084/v1","reasoning_effort":"low","passed":true,"tests_passed":2,"tests_total":2,"safety_violations":0,"idempotent":null,"pssa_errors":0,"inference_time_s":5.0,"tool_exec_time_s":0.0,"med_ttft_s":0.5,"prompt_tokens":200,"completion_tokens":100,"cached_tokens":0,"turns":1,"finish_reasons":["stop"]}'
        ) | Set-Content -LiteralPath (Join-Path $script:ResDir 'local_m_low.jsonl') -Encoding utf8

        # local_m_med: 1/2 pass with truncation
        @(
            '{"task_id":"t1","domain":"windows_ops","difficulty":"hard","base_url":"http://192.168.1.99:8084/v1","reasoning_effort":"medium","passed":false,"tests_passed":2,"tests_total":4,"safety_violations":1,"idempotent":false,"pssa_errors":0,"inference_time_s":20.0,"tool_exec_time_s":2.0,"med_ttft_s":2.0,"prompt_tokens":500,"completion_tokens":400,"cached_tokens":0,"turns":5,"finish_reasons":["length"]}'
            '{"task_id":"t2","domain":"ps_singleshot","difficulty":"easy","base_url":"http://192.168.1.99:8084/v1","reasoning_effort":"medium","passed":true,"tests_passed":2,"tests_total":2,"safety_violations":0,"idempotent":null,"pssa_errors":0,"inference_time_s":5.0,"tool_exec_time_s":0.0,"med_ttft_s":1.0,"prompt_tokens":200,"completion_tokens":100,"cached_tokens":0,"turns":1,"finish_reasons":["stop"]}'
        ) | Set-Content -LiteralPath (Join-Path $script:ResDir 'local_m_med.jsonl') -Encoding utf8

        # cloud_m: 1/2 pass
        @(
            '{"task_id":"t1","domain":"windows_ops","difficulty":"hard","base_url":"http://127.0.0.1:11439/v1","reasoning_effort":"default","passed":true,"tests_passed":4,"tests_total":4,"safety_violations":0,"idempotent":true,"pssa_errors":0,"inference_time_s":8.0,"tool_exec_time_s":1.0,"med_ttft_s":0.8,"prompt_tokens":400,"completion_tokens":160,"cached_tokens":0,"turns":2,"finish_reasons":["stop"]}'
            '{"task_id":"t2","domain":"ps_singleshot","difficulty":"easy","base_url":"http://127.0.0.1:11439/v1","reasoning_effort":"default","passed":false,"tests_passed":1,"tests_total":2,"safety_violations":0,"idempotent":null,"pssa_errors":0,"inference_time_s":4.0,"tool_exec_time_s":0.0,"med_ttft_s":0.4,"prompt_tokens":150,"completion_tokens":80,"cached_tokens":0,"turns":1,"finish_reasons":["stop"]}'
        ) | Set-Content -LiteralPath (Join-Path $script:ResDir 'cloud_m.jsonl') -Encoding utf8

        # private_m: should be excluded when publish=false
        @(
            '{"task_id":"t1","domain":"windows_ops","difficulty":"hard","base_url":"http://10.0.0.5:8084/v1","reasoning_effort":"low","passed":true,"tests_passed":4,"tests_total":4,"safety_violations":0,"idempotent":true,"pssa_errors":0,"inference_time_s":5.0,"tool_exec_time_s":1.0,"med_ttft_s":0.5,"prompt_tokens":100,"completion_tokens":100,"cached_tokens":0,"turns":1,"finish_reasons":["stop"]}'
        ) | Set-Content -LiteralPath (Join-Path $script:ResDir 'private_m.jsonl') -Encoding utf8
    }

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'exports sanitized leaderboard.json with best-run selection, reasoning curves, and no private base_url' {
        & $script:ExportScript -ResultsDir $script:ResDir -ModelsPath $script:ModelsFile -TasksDir $script:TasksDir -OutputPath $script:OutFile
        Test-Path -LiteralPath $script:OutFile | Should -BeTrue

        $raw = Get-Content -LiteralPath $script:OutFile -Raw
        $raw | Should -Not -Match '192\.168\.1\.99'
        $raw | Should -Not -Match '127\.0\.0\.1'
        $raw | Should -Not -Match 'private_m'

        $data = $raw | ConvertFrom-Json -Depth 12
        $data.models.Count | Should -Be 2
        $data.runs.Count | Should -Be 3
        $data.tasks.Count | Should -Be 2

        $localRun = $data.runs | Where-Object { $_.arm -eq 'local_m_low' }
        $localRun.is_best_run | Should -BeTrue
        $localRun.full_pass | Should -Be 2
        $localRun.hidden_passed | Should -Be 6
        $localRun.tok_per_s | Should -Be 20.0
        $localRun.deployment | Should -Be 'local'
        $localRun.added_at | Should -Be '2026-12-30'
        $localRun.notes | Should -Be 'Verified on local llama.cpp server.'

        $localModel = $data.models | Where-Object { $_.id -eq 'local_m' }
        $localModel.added_at | Should -Be '2026-12-30'
        $localModel.notes | Should -Be 'Verified on local llama.cpp server.'

        $medRun = $data.runs | Where-Object { $_.arm -eq 'local_m_med' }
        $medRun.is_best_run | Should -BeFalse
        $medRun.trunc_count | Should -Be 1
        $medRun.safety_violations | Should -Be 1

        $cloudModel = $data.models | Where-Object { $_.id -eq 'cloud_m' }
        $cloudModel.deployment | Should -Be 'cloud'
        $cloudModel.best_arm | Should -Be 'cloud_m'
    }
}
