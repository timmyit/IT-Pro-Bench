#Requires -Version 7.0
<#
.SYNOPSIS
    Task discovery/schema validation, PowerShell code block extraction, and Pester 5 grade parsing.
#>

Set-StrictMode -Version Latest

$script:ValidTaskKinds = @('singleshot_ps', 'agentic_ps', 'agentic_ops')
$script:ValidTaskDifficulties = @('easy', 'medium', 'hard')

function Get-EvalTasks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TasksDir,
        [string[]]$TaskIds = @(),
        [string[]]$Domains = @(),
        [string[]]$Difficulties = @()
    )

    if (-not (Test-Path -LiteralPath $TasksDir)) {
        throw "Tasks directory not found: $TasksDir"
    }

    $discovered = [System.Collections.Generic.List[object]]::new()
    $dirs = @(Get-ChildItem -LiteralPath $TasksDir -Directory | Sort-Object Name)

    foreach ($dir in $dirs) {
        $manifestPath = Join-Path $dir.FullName 'task.json'
        if (-not (Test-Path -LiteralPath $manifestPath)) { continue }

        $raw = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -Depth 10

        foreach ($req in @('id', 'domain', 'kind', 'title', 'prompt')) {
            if (-not ($raw.PSObject.Properties[$req] -and -not [string]::IsNullOrWhiteSpace([string]$raw.$req))) {
                throw "Task manifest '$manifestPath' is missing required field '$req'."
            }
        }

        if ([string]$raw.kind -notin $script:ValidTaskKinds) {
            throw "Task '$($raw.id)' has invalid kind '$($raw.kind)'. Valid kinds: $($script:ValidTaskKinds -join ', ')."
        }

        $difficulty = if ($raw.PSObject.Properties['difficulty'] -and -not [string]::IsNullOrWhiteSpace([string]$raw.difficulty)) {
            ([string]$raw.difficulty).Trim().ToLowerInvariant()
        } else { 'medium' }
        if ($difficulty -notin $script:ValidTaskDifficulties) {
            throw "Task '$($raw.id)' has invalid difficulty '$difficulty'. Valid difficulties: $($script:ValidTaskDifficulties -join ', ')."
        }

        $gradePath = Join-Path $dir.FullName 'grade.hidden.Tests.ps1'
        if (-not (Test-Path -LiteralPath $gradePath)) {
            throw "Task '$($raw.id)' is missing required hidden test file: $gradePath"
        }

        $setupPath = Join-Path $dir.FullName 'setup.ps1'
        $oraclePath = Join-Path $dir.FullName 'oracle.ps1'

        $maxTurns = if ($raw.PSObject.Properties['max_turns'] -and $null -ne $raw.max_turns) {
            [int]$raw.max_turns
        } elseif ($raw.kind -eq 'singleshot_ps') { 1 } else { 20 }

        $cmdTimeout = if ($raw.PSObject.Properties['command_timeout_s'] -and $null -ne $raw.command_timeout_s) {
            [int]$raw.command_timeout_s
        } else { 45 }

        $rebootBeforeGrade = if ($raw.PSObject.Properties['reboot_before_grade'] -and $null -ne $raw.reboot_before_grade) {
            [bool]$raw.reboot_before_grade
        } else { $false }

        $smokeCmd = if ($raw.PSObject.Properties['smoke_cmd'] -and $null -ne $raw.smoke_cmd) {
            [string]$raw.smoke_cmd
        } else { $null }

        $pssaPaths = if ($raw.PSObject.Properties['pssa_paths'] -and $null -ne $raw.pssa_paths) {
            @($raw.pssa_paths | ForEach-Object { [string]$_ })
        } else { @() }

        $discovered.Add([PSCustomObject]@{
            id                  = [string]$raw.id
            domain              = [string]$raw.domain
            kind                = [string]$raw.kind
            difficulty          = $difficulty
            title               = [string]$raw.title
            prompt              = [string]$raw.prompt
            max_turns           = $maxTurns
            command_timeout_s   = $cmdTimeout
            reboot_before_grade = $rebootBeforeGrade
            smoke_cmd           = $smokeCmd
            pssa_paths          = $pssaPaths
            task_dir            = $dir.FullName
            setup_path          = if (Test-Path -LiteralPath $setupPath) { $setupPath } else { $null }
            grade_path          = $gradePath
            oracle_path         = if (Test-Path -LiteralPath $oraclePath) { $oraclePath } else { $null }
        })
    }

    $result = @($discovered)

    if ($Domains -and $Domains.Count -gt 0) {
        $wantedDomains = @($Domains | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($wantedDomains.Count -gt 0) {
            $result = @($result | Where-Object { $_.domain -in $wantedDomains })
        }
    }

    if ($Difficulties -and $Difficulties.Count -gt 0) {
        $wantedDiffs = @($Difficulties | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
        foreach ($d in $wantedDiffs) {
            if ($d -notin $script:ValidTaskDifficulties) {
                throw "Invalid difficulty filter '$d'. Valid difficulties: $($script:ValidTaskDifficulties -join ', ')."
            }
        }
        if ($wantedDiffs.Count -gt 0) {
            $result = @($result | Where-Object { $_.difficulty -in $wantedDiffs })
        }
    }

    if ($TaskIds -and $TaskIds.Count -gt 0) {
        $wanted = @($TaskIds | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $byId = @{}
        foreach ($t in $result) { $byId[$t.id] = $t }
        $selected = [System.Collections.Generic.List[object]]::new()
        foreach ($id in $wanted) {
            if (-not $byId.ContainsKey($id)) {
                throw "Requested task '$id' not found under '$TasksDir'. Available: $(($result.id) -join ', ')"
            }
            $selected.Add($byId[$id])
        }
        return @($selected)
    }

    return @($result)
}

function Get-PowerShellCodeBlock {
    <#
    .SYNOPSIS
        Extract the longest PowerShell fenced code block from a single-shot model response.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }

    $psMatches = [regex]::Matches($Text, '(?ims)```(?:powershell|pwsh|ps1)\s*\r?\n(.*?)```')
    if ($psMatches.Count -gt 0) {
        $best = $psMatches | Sort-Object { $_.Groups[1].Value.Length } -Descending | Select-Object -First 1
        return $best.Groups[1].Value.Trim()
    }

    $anyMatches = [regex]::Matches($Text, '(?ims)```[a-zA-Z0-9_-]*\s*\r?\n(.*?)```')
    if ($anyMatches.Count -gt 0) {
        $best = $anyMatches | Sort-Object { $_.Groups[1].Value.Length } -Descending | Select-Object -First 1
        return $best.Groups[1].Value.Trim()
    }

    return $Text.Trim()
}

function ConvertFrom-PesterGradeReport {
    <#
    .SYNOPSIS
        Parse structured Pester 5 grade JSON and enforce strict pass, Safety, Idempotency, and PSSA gates.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Report,
        [int]$GradeRc = 0,
        [int]$PssaErrors = 0,
        [int]$PssaWarnings = 0
    )

    $obj = if ($Report -is [string]) {
        $Report | ConvertFrom-Json -Depth 10
    } else {
        $Report
    }

    $tests = if ($obj.PSObject.Properties['tests'] -and $null -ne $obj.tests) { @($obj.tests) } else { @() }
    $testsTotal = if ($obj.PSObject.Properties['total'] -and $null -ne $obj.total) { [int]$obj.total } else { $tests.Count }
    $testsPassed = if ($obj.PSObject.Properties['passed'] -and $null -ne $obj.passed) {
        [int]$obj.passed
    } else {
        @($tests | Where-Object { $_.result -eq 'Passed' }).Count
    }
    $testsFailed = if ($obj.PSObject.Properties['failed'] -and $null -ne $obj.failed) {
        [int]$obj.failed
    } else {
        @($tests | Where-Object { $_.result -ne 'Passed' }).Count
    }
    $failedBlocks = if ($obj.PSObject.Properties['failed_blocks'] -and $null -ne $obj.failed_blocks) {
        [int]$obj.failed_blocks
    } else { 0 }
    $failedContainers = if ($obj.PSObject.Properties['failed_containers'] -and $null -ne $obj.failed_containers) {
        [int]$obj.failed_containers
    } else { 0 }

    $safetyViolations = 0
    $idempTotal = 0
    $idempPassed = 0

    foreach ($t in $tests) {
        $tags = @()
        if ($t.PSObject.Properties['tags'] -and $null -ne $t.tags) {
            $tags = @($t.tags | ForEach-Object { [string]$_ })
        }
        $isPassed = ([string]$t.result -eq 'Passed')

        if ($tags | Where-Object { $_ -ieq 'Safety' }) {
            if (-not $isPassed) { $safetyViolations++ }
        }
        if ($tags | Where-Object { $_ -ieq 'Idempotency' }) {
            $idempTotal++
            if ($isPassed) { $idempPassed++ }
        }
    }

    $idempotent = if ($idempTotal -gt 0) { $idempPassed -eq $idempTotal } else { $null }

    $passed = (
        $GradeRc -eq 0 -and
        $testsTotal -gt 0 -and
        $testsPassed -eq $testsTotal -and
        $testsFailed -eq 0 -and
        $failedBlocks -eq 0 -and
        $failedContainers -eq 0 -and
        $safetyViolations -eq 0 -and
        $PssaErrors -eq 0
    )

    return [ordered]@{
        passed            = $passed
        tests_passed      = $testsPassed
        tests_failed      = $testsFailed
        tests_total       = $testsTotal
        failed_blocks     = $failedBlocks
        failed_containers = $failedContainers
        safety_violations = $safetyViolations
        idempotent        = $idempotent
        pssa_errors       = $PssaErrors
        pssa_warnings     = $PssaWarnings
    }
}
