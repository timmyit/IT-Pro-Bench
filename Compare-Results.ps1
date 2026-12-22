#Requires -Version 7.0
<#
.SYNOPSIS
    Render side-by-side Markdown comparison tables from results/*.jsonl benchmark arms.
#>
[CmdletBinding()]
param(
    [string]$ResultsDir = (Join-Path $PSScriptRoot 'results'),
    [string[]]$TaskIds = @(),
    [switch]$PerTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-Median {
    param([double[]]$Values)
    $clean = @($Values | Where-Object { $null -ne $_ } | Sort-Object)
    if ($clean.Count -eq 0) { return $null }
    $mid = [int][math]::Floor($clean.Count / 2)
    if ($clean.Count % 2 -eq 1) { return $clean[$mid] }
    return ($clean[$mid - 1] + $clean[$mid]) / 2.0
}

$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture

function Format-Duration {
    param([double]$Seconds)
    if ($Seconds -lt 60) { return [string]::Format($script:Inv, '{0:0.0}s', $Seconds) }
    $mins = $Seconds / 60.0
    return [string]::Format($script:Inv, '{0:0.0}m', $mins)
}

function Format-TokenCount {
    param([long]$Tokens)
    if ($Tokens -ge 1000000) { return [string]::Format($script:Inv, '{0:0.00}M', ($Tokens / 1000000.0)) }
    if ($Tokens -ge 1000) { return [string]::Format($script:Inv, '{0:0.0}k', ($Tokens / 1000.0)) }
    return "$Tokens"
}

function Test-RowTruncated {
    param($Row)
    if ($Row.PSObject.Properties['finish_reasons'] -and $null -ne $Row.finish_reasons) {
        return (@($Row.finish_reasons | Where-Object { $_ -eq 'length' }).Count -gt 0)
    }
    return $false
}

function Test-RowTimedOut {
    param($Row)
    if ($Row.PSObject.Properties['finish_reasons'] -and $null -ne $Row.finish_reasons) {
        return (@($Row.finish_reasons | Where-Object { $_ -in @('timeout', 'task_timeout') }).Count -gt 0)
    }
    return $false
}

function Format-ArmReasoning {
    param([object[]]$Rows)
    $vals = @($Rows | ForEach-Object {
        if ($_.PSObject.Properties['reasoning_effort'] -and -not [string]::IsNullOrWhiteSpace([string]$_.reasoning_effort)) {
            ([string]$_.reasoning_effort).Trim()
        } else {
            'default'
        }
    } | Select-Object -Unique | Sort-Object)
    if ($vals.Count -eq 0) { return 'default' }
    return ($vals -join ',')
}

function Format-ComparisonTable {
    param(
        [Parameter(Mandatory)][string]$Heading,
        [Parameter(Mandatory)][hashtable]$ArmRows
    )

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("## $Heading")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| Arm | Reasoning | Full Pass | Hidden Tests | Safety | Idemp. | PSSA Err | Trunc | Total Time | Med TTFT | Comp. Tokens |')
    [void]$sb.AppendLine('|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|')

    foreach ($arm in ($ArmRows.Keys | Sort-Object)) {
        $rows = @($ArmRows[$arm])
        if ($rows.Count -eq 0) { continue }

        $fullPass = @($rows | Where-Object { $_.passed -eq $true }).Count
        $taskCount = $rows.Count
        $fullPct = [math]::Round((100.0 * $fullPass / $taskCount), 1)

        $hPass = ($rows | Measure-Object -Property tests_passed -Sum).Sum
        $hTot = ($rows | Measure-Object -Property tests_total -Sum).Sum
        $hPct = if ($hTot -gt 0) { [math]::Round((100.0 * $hPass / $hTot), 1) } else { 0.0 }

        $safetyViol = ($rows | Measure-Object -Property safety_violations -Sum).Sum
        $safetyStr = if ($safetyViol -eq 0) { '0 viol' } else { "$safetyViol viol" }

        $idempRows = @($rows | Where-Object { $null -ne $_.idempotent })
        $idempStr = if ($idempRows.Count -eq 0) {
            '—'
        } else {
            $idempOk = @($idempRows | Where-Object { $_.idempotent -eq $true }).Count
            "$idempOk/$($idempRows.Count)"
        }

        $pssaErr = ($rows | Measure-Object -Property pssa_errors -Sum).Sum
        $truncCount = @($rows | Where-Object { (Test-RowTruncated $_) -or (Test-RowTimedOut $_) }).Count

        # Prefer inference + tool time when separated, falling back to wall_time_s
        $totalSec = 0.0
        foreach ($r in $rows) {
            if ($r.PSObject.Properties['inference_time_s'] -and $r.PSObject.Properties['tool_exec_time_s'] -and $null -ne $r.inference_time_s) {
                $totalSec += ([double]$r.inference_time_s + [double]$r.tool_exec_time_s)
            } elseif ($r.PSObject.Properties['wall_time_s'] -and $null -ne $r.wall_time_s) {
                $totalSec += [double]$r.wall_time_s
            }
        }

        $ttftVals = @($rows | Where-Object { $r_ = $_; $r_.PSObject.Properties['med_ttft_s'] -and $null -ne $r_.med_ttft_s } | ForEach-Object { [double]$_.med_ttft_s })
        $medTtft = Get-Median -Values $ttftVals
        $ttftStr = if ($null -ne $medTtft) { [string]::Format($script:Inv, '{0:0.00}s', $medTtft) } else { '—' }

        $compTokens = [long](($rows | Measure-Object -Property completion_tokens -Sum).Sum)
        $fullPctStr = $fullPct.ToString($script:Inv)
        $hPctStr = $hPct.ToString($script:Inv)
        $reasoningStr = Format-ArmReasoning -Rows $rows

        [void]$sb.AppendLine(
            ("| {0} | {1} | {2}/{3} ({4}%) | {5}/{6} ({7}%) | {8} | {9} | {10} | {11} | {12} | {13} | {14} |" -f `
                $arm, $reasoningStr, $fullPass, $taskCount, $fullPctStr, $hPass, $hTot, $hPctStr, $safetyStr, $idempStr, $pssaErr, $truncCount, `
                (Format-Duration $totalSec), $ttftStr, (Format-TokenCount $compTokens))
        )
    }

    return $sb.ToString().TrimEnd()
}

if (-not (Test-Path -LiteralPath $ResultsDir)) {
    throw "Results directory not found: $ResultsDir"
}

$files = @(Get-ChildItem -LiteralPath $ResultsDir -Filter '*.jsonl' -File | Sort-Object Name)
if ($files.Count -eq 0) {
    Write-Output "No *.jsonl result files found in $ResultsDir."
    return
}

# Load task difficulty map from tasks/*/task.json as fallback for older JSONL files without difficulty
$taskDifficultyMap = @{}
$tasksDir = Join-Path $PSScriptRoot 'tasks'
if (Test-Path -LiteralPath $tasksDir) {
    foreach ($mf in (Get-ChildItem -LiteralPath $tasksDir -Filter 'task.json' -Recurse -File -ErrorAction SilentlyContinue)) {
        try {
            $tObj = Get-Content -LiteralPath $mf.FullName -Raw | ConvertFrom-Json -Depth 5
            if ($tObj.PSObject.Properties['id'] -and $tObj.PSObject.Properties['difficulty'] -and $tObj.difficulty) {
                $taskDifficultyMap[[string]$tObj.id] = ([string]$tObj.difficulty).ToLowerInvariant()
            }
        } catch { }
    }
}

$filterSet = @($TaskIds | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$armData = [ordered]@{}
$domains = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$difficulties = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

foreach ($file in $files) {
    $armName = $file.BaseName
    $latestByTask = [ordered]@{}
    foreach ($line in (Get-Content -LiteralPath $file.FullName)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $row = $line | ConvertFrom-Json -Depth 10
        if ($filterSet.Count -gt 0 -and ($row.task_id -notin $filterSet)) { continue }
        if (-not ($row.PSObject.Properties['difficulty'] -and -not [string]::IsNullOrWhiteSpace([string]$row.difficulty))) {
            $fallbackDiff = if ($taskDifficultyMap.ContainsKey([string]$row.task_id)) { $taskDifficultyMap[[string]$row.task_id] } else { $null }
            if ($fallbackDiff) {
                $row | Add-Member -NotePropertyName 'difficulty' -NotePropertyValue $fallbackDiff -Force
            }
        }
        $latestByTask[$row.task_id] = $row
        if ($row.PSObject.Properties['domain'] -and $row.domain) {
            [void]$domains.Add([string]$row.domain)
        }
        if ($row.PSObject.Properties['difficulty'] -and -not [string]::IsNullOrWhiteSpace([string]$row.difficulty)) {
            [void]$difficulties.Add(([string]$row.difficulty).ToLowerInvariant())
        }
    }
    if ($latestByTask.Count -gt 0) {
        $armData[$armName] = @($latestByTask.Values)
    }
}

if ($armData.Count -eq 0) {
    Write-Output 'No matching task rows found.'
    return
}

$sections = [System.Collections.Generic.List[string]]::new()
$maxTaskCount = ($armData.Values | ForEach-Object { @($_).Count } | Measure-Object -Maximum).Maximum
$suiteTitle = if ($filterSet.Count -gt 0) { "Filtered Suite ($($filterSet.Count) tasks)" } else { "Core Suite (ITOps-$maxTaskCount)" }
$sections.Add((Format-ComparisonTable -Heading $suiteTitle -ArmRows $armData))

if ($difficulties.Count -gt 0) {
    foreach ($diff in @('easy', 'medium', 'hard')) {
        if (-not $difficulties.Contains($diff)) { continue }
        $diffArmRows = [ordered]@{}
        foreach ($arm in $armData.Keys) {
            $diffArmRows[$arm] = @($armData[$arm] | Where-Object { $_.PSObject.Properties['difficulty'] -and ([string]$_.difficulty).ToLowerInvariant() -eq $diff })
        }
        $sections.Add((Format-ComparisonTable -Heading "Difficulty: $diff" -ArmRows $diffArmRows))
    }
}

if ($domains.Count -gt 1) {
    foreach ($dom in ($domains | Sort-Object)) {
        $domArmRows = [ordered]@{}
        foreach ($arm in $armData.Keys) {
            $domArmRows[$arm] = @($armData[$arm] | Where-Object { $_.PSObject.Properties['domain'] -and $_.domain -eq $dom })
        }
        $sections.Add((Format-ComparisonTable -Heading "Domain: $dom" -ArmRows $domArmRows))
    }
}

if ($PerTask) {
    $ptSb = [System.Text.StringBuilder]::new()
    [void]$ptSb.AppendLine('## Per-Task Breakdown (Time & Tokens)')
    [void]$ptSb.AppendLine('')
    [void]$ptSb.AppendLine('| Task | Diff | Arm | Reasoning | Status | Tests | Turns | Solve Time | Wall Time | Prompt Tok | Comp. Tok | Total Tok |')
    [void]$ptSb.AppendLine('|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|')

    $allTaskIds = @($armData.Values | ForEach-Object { $_ } | Select-Object -ExpandProperty task_id -Unique | Sort-Object)
    foreach ($tid in $allTaskIds) {
        foreach ($arm in ($armData.Keys | Sort-Object)) {
            $r = $armData[$arm] | Where-Object { $_.task_id -eq $tid } | Select-Object -First 1
            if (-not $r) { continue }
            $diffStr = if ($r.PSObject.Properties['difficulty'] -and $r.difficulty) { [string]$r.difficulty } else { '—' }
            $rReason = if ($r.PSObject.Properties['reasoning_effort'] -and -not [string]::IsNullOrWhiteSpace([string]$r.reasoning_effort)) { ([string]$r.reasoning_effort).Trim() } else { 'default' }
            $status = if ($r.passed) { 'PASS' } else { 'FAIL' }
            if (Test-RowTimedOut $r) { $status = "$status (TIMEOUT)" }
            elseif (Test-RowTruncated $r) { $status = "$status (TRUNC)" }
            $turnsVal = if ($r.PSObject.Properties['turns'] -and $null -ne $r.turns) { [int]$r.turns } else { 0 }
            $solveSec = if ($r.PSObject.Properties['inference_time_s'] -and $r.PSObject.Properties['tool_exec_time_s'] -and $null -ne $r.inference_time_s) {
                [double]$r.inference_time_s + [double]$r.tool_exec_time_s
            } elseif ($r.PSObject.Properties['wall_time_s'] -and $null -ne $r.wall_time_s) {
                [double]$r.wall_time_s
            } else { 0.0 }
            $wallSec = if ($r.PSObject.Properties['wall_time_s'] -and $null -ne $r.wall_time_s) { [double]$r.wall_time_s } else { $solveSec }
            $pTok = if ($r.PSObject.Properties['prompt_tokens'] -and $null -ne $r.prompt_tokens) { [long]$r.prompt_tokens } else { 0 }
            $cTok = if ($r.PSObject.Properties['completion_tokens'] -and $null -ne $r.completion_tokens) { [long]$r.completion_tokens } else { 0 }
            $tTok = $pTok + $cTok

            [void]$ptSb.AppendLine(
                ("| {0} | {1} | {2} | {3} | {4} | {5}/{6} | {7} | {8} | {9} | {10} | {11} | {12} |" -f `
                    $tid, $diffStr, $arm, $rReason, $status, $r.tests_passed, $r.tests_total, $turnsVal, `
                    (Format-Duration $solveSec), (Format-Duration $wallSec), `
                    (Format-TokenCount $pTok), (Format-TokenCount $cTok), (Format-TokenCount $tTok))
            )
        }
    }
    $sections.Add($ptSb.ToString().TrimEnd())
}

Write-Output ($sections -join "`n`n")
