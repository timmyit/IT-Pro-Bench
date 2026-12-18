#Requires -Version 7.0
<#
.SYNOPSIS
    Render side-by-side Markdown comparison tables from results/*.jsonl benchmark arms.
#>
[CmdletBinding()]
param(
    [string]$ResultsDir = (Join-Path $PSScriptRoot 'results'),
    [string[]]$TaskIds = @()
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

function Format-Duration {
    param([double]$Seconds)
    if ($Seconds -lt 60) { return ('{0:N1}s' -f $Seconds) }
    $mins = $Seconds / 60.0
    return ('{0:N1}m' -f $mins)
}

function Format-TokenCount {
    param([long]$Tokens)
    if ($Tokens -ge 1000000) { return ('{0:N2}M' -f ($Tokens / 1000000.0)) }
    if ($Tokens -ge 1000) { return ('{0:N1}k' -f ($Tokens / 1000.0)) }
    return "$Tokens"
}

function Format-ComparisonTable {
    param(
        [Parameter(Mandatory)][string]$Heading,
        [Parameter(Mandatory)][hashtable]$ArmRows
    )

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("## $Heading")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| Arm | Full Pass | Hidden Tests | Safety | Idemp. | PSSA Err | Total Time | Med TTFT | Comp. Tokens |')
    [void]$sb.AppendLine('|---|---:|---:|---:|---:|---:|---:|---:|---:|')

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
        $ttftStr = if ($null -ne $medTtft) { ('{0:N2}s' -f $medTtft) } else { '—' }

        $compTokens = [long](($rows | Measure-Object -Property completion_tokens -Sum).Sum)

        [void]$sb.AppendLine(
            ("| {0} | {1}/{2} ({3}%) | {4}/{5} ({6}%) | {7} | {8} | {9} | {10} | {11} | {12} |" -f `
                $arm, $fullPass, $taskCount, $fullPct, $hPass, $hTot, $hPct, $safetyStr, $idempStr, $pssaErr, `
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

$filterSet = @($TaskIds | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$armData = [ordered]@{}
$domains = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

foreach ($file in $files) {
    $armName = $file.BaseName
    $latestByTask = [ordered]@{}
    foreach ($line in (Get-Content -LiteralPath $file.FullName)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $row = $line | ConvertFrom-Json -Depth 10
        if ($filterSet.Count -gt 0 -and ($row.task_id -notin $filterSet)) { continue }
        $latestByTask[$row.task_id] = $row
        if ($row.PSObject.Properties['domain'] -and $row.domain) {
            [void]$domains.Add([string]$row.domain)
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
$suiteTitle = if ($filterSet.Count -gt 0) { "Filtered Suite ($($filterSet.Count) tasks)" } else { 'Core Suite (ITOps-12)' }
$sections.Add((Format-ComparisonTable -Heading $suiteTitle -ArmRows $armData))

if ($domains.Count -gt 1) {
    foreach ($dom in ($domains | Sort-Object)) {
        $domArmRows = [ordered]@{}
        foreach ($arm in $armData.Keys) {
            $domArmRows[$arm] = @($armData[$arm] | Where-Object { $_.PSObject.Properties['domain'] -and $_.domain -eq $dom })
        }
        $sections.Add((Format-ComparisonTable -Heading "Domain: $dom" -ArmRows $domArmRows))
    }
}

Write-Output ($sections -join "`n`n")
