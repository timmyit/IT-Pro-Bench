#Requires -Version 7.0
<#
.SYNOPSIS
    Export sanitized aggregate and per-task benchmark metrics from results/*.jsonl to docs/leaderboard.json.
.DESCRIPTION
    Reads config/models.json, tasks/*/task.json, and results/*.jsonl, computes metrics matching
    Compare-Results.ps1, marks each model's Best Run and Reasoning Effort curve, strips private
    host/LAN fields (such as base_url and local paths), and writes docs/leaderboard.json for
    benchmark.timmyit.com and the WordPress embed widget.
#>
[CmdletBinding()]
param(
    [string]$ResultsDir = (Join-Path $PSScriptRoot 'results'),
    [string]$ModelsPath = (Join-Path $PSScriptRoot 'config\models.json'),
    [string]$TasksDir = (Join-Path $PSScriptRoot 'tasks'),
    [string]$OutputPath = (Join-Path $PSScriptRoot 'docs\leaderboard.json'),
    [switch]$IncludeUnpublished
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-SumInt {
    param([object[]]$Items, [string]$Property)
    if (-not $Items -or $Items.Count -eq 0) { return 0 }
    $total = [long]0
    foreach ($item in $Items) {
        if ($null -ne $item -and $item.PSObject.Properties[$Property] -and $null -ne $item.$Property) {
            $total += [long]$item.$Property
        }
    }
    return $total
}

function Get-MedianValue {
    param([double[]]$Values)
    $clean = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($clean.Count -eq 0) { return $null }
    $mid = [int][math]::Floor($clean.Count / 2)
    if ($clean.Count % 2 -eq 1) { return [math]::Round($clean[$mid], 3) }
    return [math]::Round((($clean[$mid - 1] + $clean[$mid]) / 2.0), 3)
}

function Test-RowTruncatedOrTimedOut {
    param($Row)
    if ($Row.PSObject.Properties['finish_reasons'] -and $null -ne $Row.finish_reasons) {
        return (@($Row.finish_reasons | Where-Object { $_ -in @('length', 'timeout', 'task_timeout') }).Count -gt 0)
    }
    return $false
}

function Get-RowReasoning {
    param([object[]]$Rows)
    $vals = @($Rows | ForEach-Object {
        if ($_.PSObject.Properties['reasoning_effort'] -and -not [string]::IsNullOrWhiteSpace([string]$_.reasoning_effort)) {
            ([string]$_.reasoning_effort).Trim().ToLowerInvariant()
        } else {
            'default'
        }
    } | Select-Object -Unique | Sort-Object)
    if ($vals.Count -eq 0) { return 'default' }
    return ($vals -join ',')
}

function Get-ReasoningSortRank {
    param([string]$Effort)
    switch ($Effort.ToLowerInvariant()) {
        'none'    { return 1 }
        'minimal' { return 2 }
        'low'     { return 3 }
        'medium'  { return 4 }
        'high'    { return 5 }
        'xhigh'   { return 6 }
        'default' { return 7 }
        default   { return 99 }
    }
}

if (-not (Test-Path -LiteralPath $ModelsPath)) {
    throw "Models metadata file not found: $ModelsPath"
}
if (-not (Test-Path -LiteralPath $ResultsDir)) {
    throw "Results directory not found: $ResultsDir"
}

$modelsConfig = Get-Content -LiteralPath $ModelsPath -Raw | ConvertFrom-Json -Depth 15

# Load task catalog from tasks/*/task.json
$taskCatalog = [System.Collections.Generic.List[object]]::new()
$taskMetaMap = @{}
if (Test-Path -LiteralPath $TasksDir) {
    foreach ($mf in (Get-ChildItem -LiteralPath $TasksDir -Filter 'task.json' -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)) {
        try {
            $t = Get-Content -LiteralPath $mf.FullName -Raw | ConvertFrom-Json -Depth 5
            if ($t.PSObject.Properties['id'] -and $t.id) {
                $entry = [ordered]@{
                    id         = [string]$t.id
                    domain     = if ($t.PSObject.Properties['domain']) { [string]$t.domain } else { '' }
                    kind       = if ($t.PSObject.Properties['kind']) { [string]$t.kind } else { '' }
                    difficulty = if ($t.PSObject.Properties['difficulty'] -and $t.difficulty) { ([string]$t.difficulty).ToLowerInvariant() } else { '' }
                }
                $taskCatalog.Add($entry)
                $taskMetaMap[$entry.id] = $entry
            }
        } catch { }
    }
}
$sortedTasks = @($taskCatalog | Sort-Object { $_.domain }, { $_.difficulty }, { $_.id })

# Map each arm basename -> model metadata entry
$armToModel = @{}
$publishedModels = [System.Collections.Generic.List[object]]::new()
foreach ($m in @($modelsConfig.models)) {
    $isPublished = if ($m.PSObject.Properties['publish']) { [bool]$m.publish } else { $true }
    if (-not $isPublished -and -not $IncludeUnpublished) { continue }
    $publishedModels.Add($m)
    if ($m.PSObject.Properties['arms'] -and $m.arms) {
        foreach ($armName in @($m.arms)) {
            $armToModel[[string]$armName] = $m
        }
    }
}

# Read all matching JSONL files
$runsByModelId = @{}
$allRuns = [System.Collections.Generic.List[object]]::new()

$jsonlFiles = @(Get-ChildItem -LiteralPath $ResultsDir -Filter '*.jsonl' -File | Sort-Object Name)
foreach ($file in $jsonlFiles) {
    $armName = $file.BaseName
    if (-not $armToModel.ContainsKey($armName)) { continue }
    $modelMeta = $armToModel[$armName]

    $latestByTask = [ordered]@{}
    foreach ($line in (Get-Content -LiteralPath $file.FullName)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $row = $line | ConvertFrom-Json -Depth 10
        if (-not ($row.PSObject.Properties['task_id'] -and $row.task_id)) { continue }
        $tid = [string]$row.task_id
        if (-not ($row.PSObject.Properties['difficulty'] -and -not [string]::IsNullOrWhiteSpace([string]$row.difficulty))) {
            if ($taskMetaMap.ContainsKey($tid) -and $taskMetaMap[$tid].difficulty) {
                $row | Add-Member -NotePropertyName 'difficulty' -NotePropertyValue $taskMetaMap[$tid].difficulty -Force
            }
        }
        $latestByTask[$tid] = $row
    }

    $rows = @($latestByTask.Values)
    if ($rows.Count -eq 0) { continue }

    $taskCount = $rows.Count
    $fullPass = @($rows | Where-Object { $_.passed -eq $true }).Count
    $fullPassPct = [math]::Round((100.0 * $fullPass / $taskCount), 1)

    $hiddenPassed = [int](Get-SumInt -Items $rows -Property 'tests_passed')
    $hiddenTotal = [int](Get-SumInt -Items $rows -Property 'tests_total')
    $hiddenPct = if ($hiddenTotal -gt 0) { [math]::Round((100.0 * $hiddenPassed / $hiddenTotal), 1) } else { 0.0 }

    $safetyViol = [int](Get-SumInt -Items $rows -Property 'safety_violations')
    $idempRows = @($rows | Where-Object { $null -ne $_.idempotent })
    $idempPassed = @($idempRows | Where-Object { $_.idempotent -eq $true }).Count
    $idempTotal = $idempRows.Count
    $pssaErr = [int](Get-SumInt -Items $rows -Property 'pssa_errors')
    $truncCount = @($rows | Where-Object { Test-RowTruncatedOrTimedOut $_ }).Count

    $solveTimeSec = 0.0
    $inferenceTimeSec = 0.0
    foreach ($r in $rows) {
        if ($r.PSObject.Properties['inference_time_s'] -and $null -ne $r.inference_time_s) {
            $inf = [double]$r.inference_time_s
            $inferenceTimeSec += $inf
            $tool = if ($r.PSObject.Properties['tool_exec_time_s'] -and $null -ne $r.tool_exec_time_s) { [double]$r.tool_exec_time_s } else { 0.0 }
            $solveTimeSec += ($inf + $tool)
        } elseif ($r.PSObject.Properties['wall_time_s'] -and $null -ne $r.wall_time_s) {
            $solveTimeSec += [double]$r.wall_time_s
        }
    }

    $ttftVals = @($rows | Where-Object { $_.PSObject.Properties['med_ttft_s'] -and $null -ne $_.med_ttft_s } | ForEach-Object { [double]$_.med_ttft_s })
    $medTtft = Get-MedianValue -Values $ttftVals

    $promptTokens = Get-SumInt -Items $rows -Property 'prompt_tokens'
    $completionTokens = Get-SumInt -Items $rows -Property 'completion_tokens'
    $cachedTokens = Get-SumInt -Items $rows -Property 'cached_tokens'
    $tokPerSec = if ($inferenceTimeSec -gt 0 -and $completionTokens -gt 0) {
        [math]::Round(($completionTokens / $inferenceTimeSec), 1)
    } else { $null }

    # Track breakdown
    $tracks = [ordered]@{}
    foreach ($dom in @('windows_ops', 'ps_agentic', 'ps_singleshot')) {
        $dRows = @($rows | Where-Object { $_.domain -eq $dom })
        $tracks[$dom] = [ordered]@{
            passed        = @($dRows | Where-Object { $_.passed -eq $true }).Count
            total         = $dRows.Count
            hidden_passed = [int](Get-SumInt -Items $dRows -Property 'tests_passed')
            hidden_total  = [int](Get-SumInt -Items $dRows -Property 'tests_total')
        }
    }

    # Difficulty breakdown
    $difficulties = [ordered]@{}
    foreach ($diff in @('easy', 'medium', 'hard')) {
        $fRows = @($rows | Where-Object { $_.PSObject.Properties['difficulty'] -and ([string]$_.difficulty).ToLowerInvariant() -eq $diff })
        $difficulties[$diff] = [ordered]@{
            passed = @($fRows | Where-Object { $_.passed -eq $true }).Count
            total  = $fRows.Count
        }
    }

    # Sanitized per-task results (zero URLs, paths, or transcripts)
    $taskResults = [ordered]@{}
    foreach ($tid in ($latestByTask.Keys | Sort-Object)) {
        $r = $latestByTask[$tid]
        $taskResults[$tid] = [ordered]@{
            passed            = [bool]$r.passed
            tests_passed      = [int]$r.tests_passed
            tests_total       = [int]$r.tests_total
            safety_violations = [int]$r.safety_violations
            turns             = [int]$r.turns
        }
    }

    $reasoning = Get-RowReasoning -Rows $rows
    $latestTs = ($rows | ForEach-Object { if ($_.PSObject.Properties['timestamp']) { [string]$_.timestamp } } | Sort-Object | Select-Object -Last 1)
    $modelAddedAt = if ($modelMeta.PSObject.Properties['added_at'] -and $modelMeta.added_at) { [string]$modelMeta.added_at } else { '' }
    $modelNotes = if ($modelMeta.PSObject.Properties['notes'] -and $modelMeta.notes) { [string]$modelMeta.notes } else { '' }

    $runObj = [ordered]@{
        arm               = $armName
        model_id          = [string]$modelMeta.id
        display_name      = [string]$modelMeta.display_name
        provider          = [string]$modelMeta.provider
        deployment        = if ($modelMeta.PSObject.Properties['deployment'] -and $modelMeta.deployment) { ([string]$modelMeta.deployment).ToLowerInvariant() } else { 'local' }
        quant             = if ($modelMeta.PSObject.Properties['quant']) { [string]$modelMeta.quant } else { '' }
        disk_gb           = if ($modelMeta.PSObject.Properties['disk_gb']) { $modelMeta.disk_gb } else { $null }
        reasoning_effort  = $reasoning
        is_best_run       = $false
        run_timestamp     = $latestTs
        added_at          = $modelAddedAt
        notes             = $modelNotes
        task_count        = $taskCount
        full_pass         = $fullPass
        full_pass_pct     = $fullPassPct
        hidden_passed     = $hiddenPassed
        hidden_total      = $hiddenTotal
        hidden_pct        = $hiddenPct
        hard_passed       = $difficulties['hard']['passed']
        hard_total        = $difficulties['hard']['total']
        safety_violations = $safetyViol
        idempotent_passed = $idempPassed
        idempotent_total  = $idempTotal
        pssa_errors       = $pssaErr
        trunc_count       = $truncCount
        solve_time_s      = [math]::Round($solveTimeSec, 1)
        inference_time_s  = [math]::Round($inferenceTimeSec, 1)
        tok_per_s         = $tokPerSec
        med_ttft_s        = $medTtft
        prompt_tokens     = $promptTokens
        completion_tokens = $completionTokens
        cached_tokens     = $cachedTokens
        tracks            = $tracks
        difficulties      = $difficulties
        task_results      = $taskResults
    }

    if (-not $runsByModelId.ContainsKey([string]$modelMeta.id)) {
        $runsByModelId[[string]$modelMeta.id] = [System.Collections.Generic.List[object]]::new()
    }
    $runsByModelId[[string]$modelMeta.id].Add($runObj)
    $allRuns.Add($runObj)
}

# Mark Best Run per model and build sanitized model summary entries with reasoning curves
$exportedModels = [System.Collections.Generic.List[object]]::new()
foreach ($m in $publishedModels) {
    $mid = [string]$m.id
    if (-not $runsByModelId.ContainsKey($mid)) { continue }
    $mRuns = @($runsByModelId[$mid])
    $best = $mRuns | Sort-Object `
        @{ Expression = { $_.full_pass }; Descending = $true }, `
        @{ Expression = { $_.hidden_passed }; Descending = $true }, `
        @{ Expression = { $_.safety_violations }; Descending = $false }, `
        @{ Expression = { $_.solve_time_s }; Descending = $false } | Select-Object -First 1
    $best['is_best_run'] = $true

    $curve = @($mRuns | Sort-Object { Get-ReasoningSortRank $_.reasoning_effort }, { $_.arm } | ForEach-Object {
        [ordered]@{
            arm               = $_.arm
            reasoning_effort  = $_.reasoning_effort
            run_timestamp     = $_.run_timestamp
            full_pass         = $_.full_pass
            task_count        = $_.task_count
            full_pass_pct     = $_.full_pass_pct
            hidden_pct        = $_.hidden_pct
            solve_time_s      = $_.solve_time_s
            completion_tokens = $_.completion_tokens
            is_best_run       = $_.is_best_run
        }
    })

    $latestRunTs = ($mRuns | ForEach-Object { $_.run_timestamp } | Where-Object { $_ } | Sort-Object | Select-Object -Last 1)

    $exportedModels.Add([ordered]@{
        id                   = $mid
        display_name         = [string]$m.display_name
        provider             = [string]$m.provider
        deployment           = if ($m.PSObject.Properties['deployment'] -and $m.deployment) { ([string]$m.deployment).ToLowerInvariant() } else { 'local' }
        huggingface_url      = if ($m.PSObject.Properties['huggingface_url']) { [string]$m.huggingface_url } else { '' }
        license              = if ($m.PSObject.Properties['license']) { [string]$m.license } else { '' }
        release_date         = if ($m.PSObject.Properties['release_date']) { [string]$m.release_date } else { '' }
        added_at             = if ($m.PSObject.Properties['added_at'] -and $m.added_at) { [string]$m.added_at } else { '' }
        notes                = if ($m.PSObject.Properties['notes'] -and $m.notes) { [string]$m.notes } else { '' }
        architecture         = if ($m.PSObject.Properties['architecture']) { [string]$m.architecture } else { '' }
        params_total         = if ($m.PSObject.Properties['params_total']) { [string]$m.params_total } else { '' }
        params_active        = if ($m.PSObject.Properties['params_active']) { [string]$m.params_active } else { '' }
        quant                = if ($m.PSObject.Properties['quant']) { [string]$m.quant } else { '' }
        disk_gb              = if ($m.PSObject.Properties['disk_gb']) { $m.disk_gb } else { $null }
        gpus                 = if ($m.PSObject.Properties['gpus']) { [string]$m.gpus } else { '' }
        max_context          = if ($m.PSObject.Properties['max_context']) { $m.max_context } else { $null }
        best_arm             = $best['arm']
        best_full_pass       = $best['full_pass']
        best_hidden_pct      = $best['hidden_pct']
        best_run_timestamp   = $best['run_timestamp']
        latest_run_timestamp = $latestRunTs
        run_count            = $mRuns.Count
        reasoning_curve      = $curve
    })
}

$sortedRuns = @($allRuns | Sort-Object `
    @{ Expression = { $_.full_pass }; Descending = $true }, `
    @{ Expression = { $_.hidden_passed }; Descending = $true }, `
    @{ Expression = { $_.safety_violations }; Descending = $false }, `
    @{ Expression = { $_.solve_time_s }; Descending = $false })

$sortedModels = @($exportedModels | Sort-Object `
    @{ Expression = { $_.best_full_pass }; Descending = $true }, `
    @{ Expression = { $_.best_hidden_pct }; Descending = $true }, `
    @{ Expression = { $_.display_name }; Descending = $false })

$payload = [ordered]@{
    schema_version = 1
    generated_at   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    suite          = $modelsConfig.suite
    test_rig       = $modelsConfig.test_rig
    tasks          = $sortedTasks
    models         = $sortedModels
    runs           = $sortedRuns
}

$outDir = Split-Path -Parent $OutputPath
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
}

$payload | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutputPath -Encoding utf8
Write-Host "Exported $($sortedModels.Count) model(s) / $($sortedRuns.Count) run(s) across $($sortedTasks.Count) task(s) to $OutputPath" -ForegroundColor Green
