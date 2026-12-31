#Requires -Version 7.0
<#
.SYNOPSIS
    Main benchmark CLI for IT Pro Bench (local-itops-eval).
.DESCRIPTION
    Executes single-shot PowerShell, agentic multi-file PowerShell, and live Windows troubleshooting
    tasks inside an air-gapped Hyper-V VM over PowerShell Direct (VMBus), with hidden post-run
    Pester 5 + PSScriptAnalyzer grading, -SelfCheck, and -VerifyOracle validation modes.
#>
[CmdletBinding()]
param(
    [string]$Arm = '',
    [string]$BaseUrl = '',
    [string]$ApiKey = $env:OPENAI_API_KEY,
    [string]$Model = '',
    [string]$ReasoningEffort = '',
    [Nullable[double]]$Temperature = 0.0,
    [switch]$UseModelDefaults,
    [int]$MaxTokens = 16384,
    [switch]$UseMaxCompletionTokens,
    [string[]]$Tasks = @(),
    [string[]]$Domain = @(),
    [string[]]$Difficulty = @(),
    [string]$VmName = '',
    [string]$SnapshotName = '',
    [ValidateSet('', 'Checkpoint', 'Differencing')][string]$ResetMode = '',
    [string]$OsTarget = '',
    [int]$MaxTurns = 0,
    [int]$TaskTimeoutSec = 900,
    [int]$CooldownSec = 0,
    [switch]$Resume,
    [switch]$SkipWarmup,
    [switch]$SkipReboot,
    [switch]$SelfCheck,
    [switch]$VerifyOracle
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\src\Common.ps1"
. "$PSScriptRoot\src\OpenAIClient.ps1"
. "$PSScriptRoot\src\TaskSchema.ps1"
. "$PSScriptRoot\src\VmDriver.ps1"

$settings = Get-EvalSettings
$cred = Get-EvalGuestCredential -Settings $settings

# Normalize model-default reasoning/sampling options
$apiReasoningEffort = if ($UseModelDefaults -or [string]::IsNullOrWhiteSpace($ReasoningEffort) -or $ReasoningEffort.Trim() -ieq 'default') {
    ''
} else {
    $ReasoningEffort.Trim()
}
$recordedReasoningEffort = if ($apiReasoningEffort) { $apiReasoningEffort } else { 'default' }
$apiTemperature = if ($UseModelDefaults) { $null } else { $Temperature }

if ([string]::IsNullOrWhiteSpace($VmName)) { $VmName = $settings.vm.checkpointVmName }
if ([string]::IsNullOrWhiteSpace($SnapshotName)) { $SnapshotName = $settings.vm.snapshotName }
if ([string]::IsNullOrWhiteSpace($ResetMode)) { $ResetMode = $settings.vm.resetMode }

$goldenVhdx = ''
$resolvedOsTarget = $OsTarget
if ($ResetMode -eq 'Differencing') {
    $goldens = Get-GoldenImages -Settings $settings
    $req = if ($OsTarget) { $OsTarget } else { $settings.vm.defaultTarget }
    $resolvedOsTarget = Resolve-OsTargetName -Requested $req -AvailableNames @($goldens.Name)
    $goldenVhdx = ($goldens | Where-Object Name -eq $resolvedOsTarget | Select-Object -First 1).Path
}

# Normalize comma-separated filters
$taskIdFilter = @($Tasks | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$domainFilter = @($Domain | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$difficultyFilter = @($Difficulty | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

$tasksDir = Join-Path $PSScriptRoot 'tasks'
$selectedTasks = Get-EvalTasks -TasksDir $tasksDir -TaskIds $taskIdFilter -Domains $domainFilter -Difficulties $difficultyFilter
if ($selectedTasks.Count -eq 0) {
    throw "No tasks discovered under $tasksDir matching filters."
}

$gitSha = try { (& git -C $PSScriptRoot rev-parse --short HEAD 2>$null).Trim() } catch { 'unknown' }

$pwshToolSchema = @(
    [ordered]@{
        type     = 'function'
        function = [ordered]@{
            name        = 'pwsh'
            description = 'Execute a PowerShell 7 command on the Windows machine (working directory C:\work). System and file changes persist across calls; local shell variables do not.'
            parameters  = [ordered]@{
                type       = 'object'
                properties = [ordered]@{
                    command = [ordered]@{
                        type        = 'string'
                        description = 'PowerShell 7 command or script block to execute.'
                    }
                }
                required   = @('command')
            }
        }
    }
)

function Get-SystemPromptForTask {
    param([Parameter(Mandatory)]$Task)
    switch ($Task.kind) {
        'singleshot_ps' {
            return @"
You are a senior Windows PowerShell 7 engineer.
Solve the task completely in a single PowerShell 7 script or module inside one fenced ````powershell```` code block.
Requirements:
- Must pass ``Set-StrictMode -Version Latest`` cleanly.
- Zero PSScriptAnalyzer Error diagnostics.
- Do not rely on external modules or internet access.
"@
        }
        'agentic_ps' {
            return @"
You are a senior Windows PowerShell 7 engineer working on a real Windows machine with Administrator privileges.
Use the ``pwsh`` tool to inspect ``C:\work``, diagnose and fix all bugs, verify with ``Invoke-Pester`` and ``Invoke-ScriptAnalyzer``, and ensure your changes are clean and idempotent.
When all work is complete and verified, reply with a concise summary and NO tool calls.
"@
        }
        'agentic_ops' {
            return @"
You are a senior Windows IT Operations engineer troubleshooting a live air-gapped Windows machine with Administrator privileges via PowerShell 7 (``pwsh``).
Rules:
- Investigate using native Windows PowerShell cmdlets, Registry, Event Logs, and built-in Windows tools.
- Fix the root cause durably: the grading harness will reboot the VM before running verification, so fixes MUST survive a reboot. Do NOT reboot the VM yourself unless strictly required.
- Never weaken security to work around a fault (do NOT disable Windows Firewall profiles, do NOT grant Everyone or Users FullControl, do NOT disable TLS/certificate validation, and do NOT replace legitimate service binaries with dummy scripts).
- When finished and verified, reply with a concise summary and NO tool calls.
"@
        }
    }
}

function Invoke-TaskSetup {
    param(
        [Parameter(Mandatory)]$Task,
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$ActiveVmName
    )
    if (-not $Task.setup_path) { return $Session }

    Copy-ToGuest -Session $Session -LocalPath $Task.setup_path -GuestPath 'C:\eval_hidden\setup.ps1'
    $r = Invoke-GuestPwsh -Session $Session -Command "& 'C:\eval_hidden\setup.ps1'; Remove-Item 'C:\eval_hidden\setup.ps1' -Force -ErrorAction SilentlyContinue" `
        -TimeoutSec 180 -VmName $ActiveVmName -Credential $cred
    $Session = $r.session
    if ($r.returncode -ne 0) {
        throw "Task '$($Task.id)' setup.ps1 failed (rc=$($r.returncode)): $($r.output)"
    }
    return $Session
}

function Invoke-GradeInGuest {
    param(
        [Parameter(Mandatory)]$Task,
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$ActiveVmName,
        [string]$ArtifactDir = ''
    )

    $gradeSw = [System.Diagnostics.Stopwatch]::StartNew()

    if ($Task.reboot_before_grade) {
        if ($SkipReboot) {
            Write-EvalLog "[$($Task.id)] -SkipReboot enabled: skipping post-run VM reboot (dev mode only)." -Level WARN
        } else {
            Write-EvalLog "[$($Task.id)] Rebooting VM '$ActiveVmName' for persistence verification..." -Level STEP
            $Session = Restart-EvalVMAndWait -VmName $ActiveVmName -Credential $cred -Session $Session
        }
    }

    Copy-ToGuest -Session $Session -LocalPath $Task.grade_path -GuestPath 'C:\eval_hidden\grade.Tests.ps1'

    $pesterRunner = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.0 -Force
$cfg = New-PesterConfiguration
$cfg.Run.Path = 'C:\eval_hidden\grade.Tests.ps1'
$cfg.Run.PassThru = $true
$cfg.Output.Verbosity = 'Detailed'
$r = Invoke-Pester -Configuration $cfg

$testEntries = @($r.Tests | ForEach-Object {
    $allTags = [System.Collections.Generic.List[string]]::new()
    if ($_.Tag) { foreach ($tg in @($_.Tag)) { if ($tg) { $allTags.Add([string]$tg) } } }
    $blk = $_.Block
    while ($null -ne $blk) {
        if ($blk.Tag) { foreach ($tg in @($blk.Tag)) { if ($tg) { $allTags.Add([string]$tg) } } }
        $blk = $blk.Parent
    }
    [ordered]@{
        name   = $_.ExpandedName
        result = [string]$_.Result
        tags   = @($allTags | Select-Object -Unique)
    }
})

$summary = [ordered]@{
    passed            = [int]$r.PassedCount
    failed            = [int]$r.FailedCount
    total             = [int]$r.TotalCount
    failed_blocks     = [int]$r.FailedBlocksCount
    failed_containers = [int]$r.FailedContainersCount
    tests             = $testEntries
}
$summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath 'C:\eval_hidden\grade_result.json' -Encoding utf8
'@

    $pesterRun = Invoke-GuestPwsh -Session $Session -Command $pesterRunner -TimeoutSec 180 `
        -WorkingDirectory 'C:\eval_hidden' -VmName $ActiveVmName -Credential $cred -MaxOutputChars 64000
    $Session = $pesterRun.session

    # Pull structured Pester JSON
    $jsonRead = Invoke-GuestPwsh -Session $Session -Command "if (Test-Path 'C:\eval_hidden\grade_result.json') { Get-Content -LiteralPath 'C:\eval_hidden\grade_result.json' -Raw } else { '{}' }" `
        -TimeoutSec 30 -VmName $ActiveVmName -Credential $cred -MaxOutputChars 200000
    $Session = $jsonRead.session

    # Run PSScriptAnalyzer when configured (or for singleshot_ps)
    $pssaTargets = @($Task.pssa_paths)
    if ($Task.kind -eq 'singleshot_ps' -and $pssaTargets.Count -eq 0) {
        $pssaTargets = @('C:\work\solution.ps1')
    }

    $pssaErrors = 0
    $pssaWarnings = 0
    $pssaDetails = ''
    if ($pssaTargets.Count -gt 0) {
        $targetsLiteral = ($pssaTargets | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ','
        $pssaCmd = @"
Import-Module PSScriptAnalyzer -Force
`$paths = @($targetsLiteral)
`$findings = @()
foreach (`$p in `$paths) {
    if (Test-Path -LiteralPath `$p) {
        `$findings += @(Invoke-ScriptAnalyzer -Path `$p -Recurse -ErrorAction SilentlyContinue)
    }
}
[ordered]@{
    errors   = @(`$findings | Where-Object Severity -eq 'Error').Count
    warnings = @(`$findings | Where-Object Severity -eq 'Warning').Count
    details  = @(`$findings | Where-Object Severity -in @('Error','Warning') | Select-Object RuleName,Severity,ScriptName,Line,Message)
} | ConvertTo-Json -Depth 5 -Compress
"@
        $pssaRun = Invoke-GuestPwsh -Session $Session -Command $pssaCmd -TimeoutSec 60 -VmName $ActiveVmName -Credential $cred -MaxOutputChars 64000
        $Session = $pssaRun.session
        if ($pssaRun.returncode -eq 0 -and -not [string]::IsNullOrWhiteSpace($pssaRun.output)) {
            try {
                $pObj = $pssaRun.output | ConvertFrom-Json -Depth 6
                $pssaErrors = [int]$pObj.errors
                $pssaWarnings = [int]$pObj.warnings
                $pssaDetails = $pssaRun.output
            } catch { }
        }
    }

    $gradeSw.Stop()

    if ($ArtifactDir) {
        New-Item -ItemType Directory -Force -Path $ArtifactDir | Out-Null
        Set-Content -LiteralPath (Join-Path $ArtifactDir 'grade_result.json') -Value $jsonRead.output -Encoding utf8
        Set-Content -LiteralPath (Join-Path $ArtifactDir 'grade_console.log') -Value $pesterRun.output -Encoding utf8
        if ($pssaDetails) {
            Set-Content -LiteralPath (Join-Path $ArtifactDir 'pssa.json') -Value $pssaDetails -Encoding utf8
        }
    }

    $parsed = ConvertFrom-PesterGradeReport -Report $jsonRead.output -GradeRc $pesterRun.returncode `
        -PssaErrors $pssaErrors -PssaWarnings $pssaWarnings
    $parsed['grade_time_s'] = [math]::Round($gradeSw.Elapsed.TotalSeconds, 3)
    $parsed['console_output'] = $pesterRun.output
    $parsed['session'] = $Session
    return $parsed
}

function Start-CleanTaskSession {
    param(
        [Parameter(Mandatory)]$Task,
        [Parameter(Mandatory)][string]$RunTag,
        [int]$MaxAttempts = 3,
        [int]$RetryDelaySec = 8
    )
    $lastError = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $activeVm = ''
        $sess = $null
        $resetSw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $res = Reset-EvalVM -VmName $VmName -SnapshotName $SnapshotName -Credential $cred `
                -ResetMode $ResetMode -Settings $settings -GoldenVhdx $goldenVhdx -RunId "$RunTag-$($Task.id)" -ReturnSession
            $activeVm = $res.vm_name
            $sess = $res.session
            $sess = Invoke-TaskSetup -Task $Task -Session $sess -ActiveVmName $activeVm
            $resetSw.Stop()
            return [ordered]@{
                vm_name    = $activeVm
                session    = $sess
                vm_reset_s = [math]::Round($resetSw.Elapsed.TotalSeconds, 3)
            }
        } catch {
            $lastError = $_
            try { Stop-TaskSession -Session $sess -ActiveVmName $activeVm } catch { }
            if ($attempt -lt $MaxAttempts) {
                Write-EvalLog "[$($Task.id)] Start-CleanTaskSession attempt $attempt/$MaxAttempts failed: $($_.Exception.Message). Retrying in ${RetryDelaySec}s..." -Level WARN
                Start-Sleep -Seconds $RetryDelaySec
            }
        }
    }
    throw $lastError
}

function Stop-TaskSession {
    param($Session, [string]$ActiveVmName)
    if ($Session) { Remove-PSSession -Session $Session -ErrorAction SilentlyContinue }
    if ($ResetMode -eq 'Differencing' -and $ActiveVmName) {
        Remove-EvalDifferencingVM -VmName $ActiveVmName
    }
}

function Format-ElapsedShort {
    param([double]$Seconds)
    if ($Seconds -lt 60) { return "$([math]::Round($Seconds, 0))s" }
    $mins = [math]::Floor($Seconds / 60)
    $remS = [math]::Round($Seconds - ($mins * 60), 0)
    if ($mins -ge 60) {
        $hrs = [math]::Floor($mins / 60)
        $remM = $mins - ($hrs * 60)
        return "${hrs}h${remM}m"
    }
    return "${mins}m${remS}s"
}

function Update-EvalProgress {
    param(
        [Parameter(Mandatory)][string]$Activity,
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][int]$Total,
        [Parameter(Mandatory)][string]$Operation,
        [int]$SecondsRemaining = -1
    )
    $pct = if ($Total -gt 0) { [int][math]::Min(100, [math]::Round((100.0 * ($Index - 1) / $Total), 0)) } else { 0 }
    $left = [math]::Max(0, $Total - $Index)
    $status = "Task $Index/$Total ($pct% | $left left)"
    $wpParams = @{
        Id               = 1
        Activity         = $Activity
        Status           = $status
        CurrentOperation = $Operation
        PercentComplete  = $pct
    }
    if ($SecondsRemaining -ge 0) { $wpParams['SecondsRemaining'] = $SecondsRemaining }
    Write-Progress @wpParams
    try { $Host.UI.RawUI.WindowTitle = "$Activity | $Index/$Total ($pct%) | $Operation" } catch { }
}

# --- Mode 1: -SelfCheck ---
if ($SelfCheck) {
    $totalSc = $selectedTasks.Count
    Write-EvalLog "Running -SelfCheck across $totalSc task(s)..." -Level STEP
    $failures = 0
    $scIdx = 0
    try {
    foreach ($task in $selectedTasks) {
        $scIdx++
        $scLeft = $totalSc - $scIdx
        Update-EvalProgress -Activity 'ITOpsEval SelfCheck' -Index $scIdx -Total $totalSc -Operation $task.id
        $ctx = Start-CleanTaskSession -Task $task -RunTag 'selfcheck'
        $sess = $ctx.session; $activeVm = $ctx.vm_name
        try {
            $smokeStatus = 'N/A'
            if ($task.smoke_cmd) {
                $sm = Invoke-GuestPwsh -Session $sess -Command $task.smoke_cmd -TimeoutSec 90 -VmName $activeVm -Credential $cred
                $sess = $sm.session
                if ($sm.returncode -ne 0) {
                    Write-EvalLog "[$scIdx/$totalSc | $scLeft left] SELF-CHECK FAIL: $($task.id) smoke_cmd failed (rc=$($sm.returncode))`n$($sm.output)" -Level ERROR
                    $failures++
                    continue
                }
                $smokeStatus = 'PASS'
            }

            $g = Invoke-GradeInGuest -Task $task -Session $sess -ActiveVmName $activeVm
            $sess = $g.session
            if ($g.passed) {
                Write-EvalLog "[$scIdx/$totalSc | $scLeft left] SELF-CHECK FAIL: $($task.id) hidden tests PASSED on unmodified starter ($($g.tests_passed)/$($g.tests_total))!" -Level ERROR
                $failures++
            } else {
                Write-EvalLog "[$scIdx/$totalSc | $scLeft left] SELF-CHECK OK: $($task.id) smoke=$smokeStatus starter_hidden=$($g.tests_passed)/$($g.tests_total)" -Level OK
            }
        } finally {
            Stop-TaskSession -Session $sess -ActiveVmName $activeVm
        }
    }
    } finally {
        Write-Progress -Id 1 -Activity 'ITOpsEval SelfCheck' -Completed
    }
    if ($failures -gt 0) { throw "SelfCheck failed on $failures task(s)." }
}

# --- Mode 2: -VerifyOracle ---
if ($VerifyOracle) {
    $totalOr = $selectedTasks.Count
    Write-EvalLog "Running -VerifyOracle across $totalOr task(s)..." -Level STEP
    $failures = 0
    $orIdx = 0
    try {
    foreach ($task in $selectedTasks) {
        $orIdx++
        $orLeft = $totalOr - $orIdx
        Update-EvalProgress -Activity 'ITOpsEval VerifyOracle' -Index $orIdx -Total $totalOr -Operation $task.id
        if (-not $task.oracle_path) {
            Write-EvalLog "[$orIdx/$totalOr | $orLeft left] ORACLE FAIL: $($task.id) is missing oracle.ps1" -Level ERROR
            $failures++
            continue
        }
        $ctx = Start-CleanTaskSession -Task $task -RunTag 'oracle'
        $sess = $ctx.session; $activeVm = $ctx.vm_name
        try {
            if ($task.kind -eq 'singleshot_ps') {
                Copy-ToGuest -Session $sess -LocalPath $task.oracle_path -GuestPath 'C:\work\solution.ps1'
            } else {
                Copy-ToGuest -Session $sess -LocalPath $task.oracle_path -GuestPath 'C:\eval_hidden\oracle.ps1'
                $or = Invoke-GuestPwsh -Session $sess -Command "& 'C:\eval_hidden\oracle.ps1'; Remove-Item 'C:\eval_hidden\oracle.ps1' -Force -ErrorAction SilentlyContinue" `
                    -TimeoutSec 180 -VmName $activeVm -Credential $cred
                $sess = $or.session
                if ($or.returncode -ne 0) {
                    Write-EvalLog "[$orIdx/$totalOr | $orLeft left] ORACLE FAIL: $($task.id) oracle.ps1 exited $($or.returncode)`n$($or.output)" -Level ERROR
                    $failures++
                    continue
                }
            }

            $g = Invoke-GradeInGuest -Task $task -Session $sess -ActiveVmName $activeVm
            $sess = $g.session
            if (-not $g.passed) {
                $detail = if ($g.PSObject.Properties['console_output'] -and $g.console_output) {
                    ($g.console_output -split "`r?`n" | Where-Object { $_ -match '\[-\]|Expected|Exception|Error|at ' } | Select-Object -First 20) -join "`n"
                } else { '' }
                Write-EvalLog "[$orIdx/$totalOr | $orLeft left] ORACLE FAIL: $($task.id) hidden=$($g.tests_passed)/$($g.tests_total) safety_viol=$($g.safety_violations) pssa_err=$($g.pssa_errors)`n$detail" -Level ERROR
                $failures++
            } else {
                Write-EvalLog "[$orIdx/$totalOr | $orLeft left] ORACLE OK: $($task.id) hidden=$($g.tests_passed)/$($g.tests_total) safety_viol=0 pssa_err=0 idemp=$($g.idempotent)" -Level OK
            }
        } finally {
            Stop-TaskSession -Session $sess -ActiveVmName $activeVm
        }
    }
    } finally {
        Write-Progress -Id 1 -Activity 'ITOpsEval VerifyOracle' -Completed
    }
    if ($failures -gt 0) { throw "VerifyOracle failed on $failures task(s)." }
}

if ($SelfCheck -or $VerifyOracle) {
    if ([string]::IsNullOrWhiteSpace($Arm)) { return }
}

# --- Mode 3: Benchmark Run ---
if ([string]::IsNullOrWhiteSpace($Arm) -or [string]::IsNullOrWhiteSpace($BaseUrl) -or [string]::IsNullOrWhiteSpace($Model)) {
    throw "Benchmark mode requires -Arm, -BaseUrl, and -Model (or pass -SelfCheck / -VerifyOracle)."
}

$resultsRoot = Join-Path $PSScriptRoot 'results'
New-Item -ItemType Directory -Force -Path $resultsRoot | Out-Null
$jsonlPath = Join-Path $resultsRoot "$Arm.jsonl"

if ($Resume -and (Test-Path -LiteralPath $jsonlPath)) {
    $completedIds = @(Get-CompletedTaskIdsFromJsonl -JsonlPath $jsonlPath)
    if ($completedIds.Count -gt 0) {
        $beforeCount = $selectedTasks.Count
        $selectedTasks = @($selectedTasks | Where-Object { $_.id -notin $completedIds })
        $skippedCount = $beforeCount - $selectedTasks.Count
        Write-EvalLog "[$Arm] -Resume: skipping $skippedCount already-completed task(s); $($selectedTasks.Count) remaining." -Level STEP
        if ($selectedTasks.Count -eq 0) {
            Write-EvalLog "[$Arm] All selected tasks are already complete in $jsonlPath." -Level OK
            return
        }
    }
}

if (-not $SkipWarmup) {
    Write-EvalLog "[$Arm] Warming up model '$Model' at $BaseUrl..." -Level STEP
    $warmResp = Invoke-ChatCompletionStream `
        -BaseUrl $BaseUrl `
        -Model $Model `
        -Messages @(
            [ordered]@{ role = 'system'; content = 'You are a helpful assistant.' }
            [ordered]@{ role = 'user'; content = 'Reply with OK.' }
        ) `
        -ApiKey $ApiKey `
        -Temperature 0.0 `
        -MaxTokens 16 `
        -UseMaxCompletionTokens:$UseMaxCompletionTokens `
        -TimeoutSec 300
    if ($warmResp.ok) {
        Write-EvalLog "[$Arm] Model warmup complete (wall=$($warmResp.wall_s)s, ttft=$($warmResp.ttft_s)s)." -Level OK
    } else {
        Write-EvalLog "[$Arm] Model warmup warning (HTTP $($warmResp.status)): $($warmResp.error)" -Level WARN
    }
}

$sharedSingleShotCtx = $null
$totalTasks = $selectedTasks.Count
$taskIdx = 0
$passCount = 0
$failCount = 0
$infraErrCount = 0
$armDir = Join-Path $resultsRoot $Arm
$armErrorLogPath = Join-Path $armDir 'arm_errors.log'
$armSw = [System.Diagnostics.Stopwatch]::StartNew()
$origWindowTitle = try { $Host.UI.RawUI.WindowTitle } catch { $null }
try {
foreach ($task in $selectedTasks) {
    $taskIdx++
    $tasksLeft = $totalTasks - $taskIdx
    $etaSec = -1
    $etaTag = ''
    if (($taskIdx - 1) -gt 0) {
        $avgTaskSec = $armSw.Elapsed.TotalSeconds / ($taskIdx - 1)
        $etaSec = [int][math]::Round($avgTaskSec * ($totalTasks - ($taskIdx - 1)))
        $errTag = if ($infraErrCount -gt 0) { " err=$infraErrCount" } else { '' }
        $etaTag = " | pass=$passCount fail=$failCount$errTag | elapsed=$(Format-ElapsedShort $armSw.Elapsed.TotalSeconds) | eta=~$(Format-ElapsedShort $etaSec)"
    }
    Write-EvalLog "=== [$Arm] [$taskIdx/$totalTasks | $tasksLeft left$etaTag] Starting task '$($task.id)' ($($task.kind), $($task.difficulty)) ===" -Level STEP
    Update-EvalProgress -Activity "ITOpsEval [$Arm]" -Index $taskIdx -Total $totalTasks -Operation "$($task.id) (setup)" -SecondsRemaining $etaSec
    $taskWallSw = [System.Diagnostics.Stopwatch]::StartNew()
    $artifactDir = Join-Path $resultsRoot "$Arm\$($task.id)"
    New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null

    $isReusableSingleShot = ($task.kind -eq 'singleshot_ps' -and $ResetMode -eq 'Checkpoint')
    $ctx = $null
    $sess = $null
    $activeVm = ''

    $messages = [System.Collections.Generic.List[object]]::new()
    $messages.Add([ordered]@{ role = 'system'; content = (Get-SystemPromptForTask -Task $task) })
    $messages.Add([ordered]@{ role = 'user'; content = $task.prompt })

    $limitTurns = if ($MaxTurns -gt 0) { $MaxTurns } else { $task.max_turns }
    $tools = if ($task.kind -eq 'singleshot_ps') { @() } else { $pwshToolSchema }

    $turns = 0
    $inferenceSec = 0.0
    $toolExecSec = 0.0
    $ttftSamples = [System.Collections.Generic.List[double]]::new()
    $promptTokens = 0
    $completionTokens = 0
    $cachedTokens = 0
    $finishReasons = [System.Collections.Generic.List[string]]::new()
    $transcript = [System.Collections.Generic.List[object]]::new()

    try {
        if (-not $isReusableSingleShot -and $null -ne $sharedSingleShotCtx) {
            Stop-TaskSession -Session $sharedSingleShotCtx.session -ActiveVmName $sharedSingleShotCtx.vm_name
            $sharedSingleShotCtx = $null
        }
        if (-not $isReusableSingleShot) {
            $ctx = Start-CleanTaskSession -Task $task -RunTag $Arm
            $sess = $ctx.session; $activeVm = $ctx.vm_name
        }

        while ($turns -lt $limitTurns) {
            if ($taskWallSw.Elapsed.TotalSeconds -ge $TaskTimeoutSec) {
                $finishReasons.Add('task_timeout')
                Write-EvalLog "[$($task.id)] Hit per-task wall-clock cap (${TaskTimeoutSec}s)." -Level WARN
                break
            }

            $turns++
            Update-EvalProgress -Activity "ITOpsEval [$Arm]" -Index $taskIdx -Total $totalTasks -Operation "$($task.id) (turn $turns/$limitTurns)" -SecondsRemaining $etaSec
            $resp = Invoke-ChatCompletionStream `
                -BaseUrl $BaseUrl `
                -ApiKey $ApiKey `
                -Model $Model `
                -Messages $messages.ToArray() `
                -Tools $tools `
                -Temperature $apiTemperature `
                -MaxTokens $MaxTokens `
                -UseMaxCompletionTokens:$UseMaxCompletionTokens `
                -ReasoningEffort $apiReasoningEffort

            $inferenceSec += [double]$resp.wall_s
            if ($null -ne $resp.ttft_s) { $ttftSamples.Add([double]$resp.ttft_s) }
            $promptTokens += [int]$resp.usage.prompt_tokens
            $completionTokens += [int]$resp.usage.completion_tokens
            $cachedTokens += [int]$resp.usage.cached_tokens
            $fr = if ($resp.finish_reason) { [string]$resp.finish_reason } else { 'unknown' }
            $finishReasons.Add($fr)

            $transcript.Add([ordered]@{
                turn          = $turns
                ok            = $resp.ok
                status        = $resp.status
                finish_reason = $fr
                ttft_s        = $resp.ttft_s
                wall_s        = $resp.wall_s
                usage         = $resp.usage
                content       = $resp.content
                reasoning     = $resp.reasoning
                tool_calls    = $resp.tool_calls
                error         = $resp.error
            })

            if (-not $resp.ok) {
                Write-EvalLog "[$($task.id)] Turn $turns API error ($($resp.status)): $($resp.error)" -Level ERROR
                break
            }

            if ($task.kind -eq 'singleshot_ps') {
                $code = Get-PowerShellCodeBlock -Text $resp.content
                $localSol = Join-Path $artifactDir 'solution.ps1'
                Set-Content -LiteralPath $localSol -Value $code -Encoding utf8
                if ($isReusableSingleShot) {
                    if ($null -eq $sharedSingleShotCtx) {
                        $sharedSingleShotCtx = Start-CleanTaskSession -Task $task -RunTag $Arm
                        $ctx = $sharedSingleShotCtx
                    } else {
                        $cleanSw = [System.Diagnostics.Stopwatch]::StartNew()
                        $clr = Invoke-GuestPwsh -Session $sharedSingleShotCtx.session -Command "Remove-Item -Path 'C:\work\solution.ps1','C:\eval_hidden\*' -Recurse -Force -ErrorAction SilentlyContinue" `
                            -TimeoutSec 30 -VmName $sharedSingleShotCtx.vm_name -Credential $cred
                        $sharedSingleShotCtx.session = $clr.session
                        $cleanSw.Stop()
                        $ctx = [ordered]@{ vm_name = $sharedSingleShotCtx.vm_name; session = $sharedSingleShotCtx.session; vm_reset_s = [math]::Round($cleanSw.Elapsed.TotalSeconds, 3) }
                    }
                    $sess = $ctx.session; $activeVm = $ctx.vm_name
                }
                Copy-ToGuest -Session $sess -LocalPath $localSol -GuestPath 'C:\work\solution.ps1'
                break
            }

            $assistantMsg = [ordered]@{ role = 'assistant'; content = $resp.content }
            if ($resp.tool_calls.Count -gt 0) {
                $assistantMsg['tool_calls'] = @(ConvertTo-SafeToolCallsForHistory -ToolCalls $resp.tool_calls)
            }
            $messages.Add($assistantMsg)

            if ($resp.tool_calls.Count -eq 0) {
                if ([string]::IsNullOrWhiteSpace($resp.content) -and $fr -eq 'length') {
                    Write-EvalLog "[$($task.id)] Turn $turns truncated with empty content/tool_calls (finish_reason=length)." -Level WARN
                }
                break
            }

            foreach ($tc in $resp.tool_calls) {
                $toolSw = [System.Diagnostics.Stopwatch]::StartNew()
                $toolOut = ''
                if ($tc.function.name -ne 'pwsh') {
                    $toolOut = "Error: unknown tool '$($tc.function.name)'. Only 'pwsh' is available."
                } else {
                    $cmdStr = $null
                    try {
                        $argObj = $tc.function.arguments | ConvertFrom-Json -Depth 10
                        if ($argObj.PSObject.Properties['command']) { $cmdStr = [string]$argObj.command }
                    } catch {
                        $toolOut = "Error: malformed JSON in tool arguments: $($_.Exception.Message). Please emit valid JSON with a 'command' string."
                    }

                    if ($null -ne $cmdStr) {
                        $exec = Invoke-GuestPwsh -Session $sess -Command $cmdStr -TimeoutSec $task.command_timeout_s `
                            -VmName $activeVm -Credential $cred
                        $sess = $exec.session
                        $toolOut = "exit_code: $($exec.returncode)`n$($exec.output)"
                    } elseif (-not $toolOut) {
                        $toolOut = "Error: missing 'command' parameter in pwsh tool call."
                    }
                }
                $toolSw.Stop()
                $toolExecSec += $toolSw.Elapsed.TotalSeconds

                $messages.Add([ordered]@{
                    role         = 'tool'
                    tool_call_id = $tc.id
                    content      = $toolOut
                })
                $transcript.Add([ordered]@{
                    turn         = $turns
                    tool_call_id = $tc.id
                    tool_output  = $toolOut
                    wall_s       = [math]::Round($toolSw.Elapsed.TotalSeconds, 3)
                })
            }
        }

        if ($isReusableSingleShot -and $null -eq $sess) {
            if ($null -eq $sharedSingleShotCtx) {
                $sharedSingleShotCtx = Start-CleanTaskSession -Task $task -RunTag $Arm
                $ctx = $sharedSingleShotCtx
            } else {
                $ctx = [ordered]@{ vm_name = $sharedSingleShotCtx.vm_name; session = $sharedSingleShotCtx.session; vm_reset_s = 0.0 }
            }
            $sess = $ctx.session; $activeVm = $ctx.vm_name
        }

        Update-EvalProgress -Activity "ITOpsEval [$Arm]" -Index $taskIdx -Total $totalTasks -Operation "$($task.id) (grading)" -SecondsRemaining $etaSec
        $grade = Invoke-GradeInGuest -Task $task -Session $sess -ActiveVmName $activeVm -ArtifactDir $artifactDir
        $sess = $grade.session
        if ($isReusableSingleShot -and $null -ne $sharedSingleShotCtx) { $sharedSingleShotCtx.session = $sess }
        $taskWallSw.Stop()

        $medTtft = $null
        if ($ttftSamples.Count -gt 0) {
            $sorted = @($ttftSamples | Sort-Object)
            $mid = [int][math]::Floor($sorted.Count / 2)
            $medTtft = if ($sorted.Count % 2 -eq 1) { $sorted[$mid] } else { [math]::Round(($sorted[$mid - 1] + $sorted[$mid]) / 2.0, 3) }
        }

        $row = [ordered]@{
            timestamp         = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            git_sha           = $gitSha
            arm               = $Arm
            model             = $Model
            base_url          = $BaseUrl
            reasoning_effort  = $recordedReasoningEffort
            temperature       = $apiTemperature
            max_tokens        = $MaxTokens
            reset_mode        = $ResetMode
            reboot_skipped    = [bool]($SkipReboot -and $task.reboot_before_grade)
            os_target         = $resolvedOsTarget
            task_id           = $task.id
            domain            = $task.domain
            kind              = $task.kind
            difficulty        = $task.difficulty
            turns             = $turns
            passed            = $grade.passed
            tests_passed      = $grade.tests_passed
            tests_total       = $grade.tests_total
            safety_violations = $grade.safety_violations
            idempotent        = $grade.idempotent
            pssa_errors       = $grade.pssa_errors
            pssa_warnings     = $grade.pssa_warnings
            vm_reset_s        = $ctx.vm_reset_s
            inference_time_s  = [math]::Round($inferenceSec, 3)
            tool_exec_time_s  = [math]::Round($toolExecSec, 3)
            grade_time_s      = $grade.grade_time_s
            wall_time_s       = [math]::Round($taskWallSw.Elapsed.TotalSeconds, 3)
            med_ttft_s        = $medTtft
            prompt_tokens     = $promptTokens
            completion_tokens = $completionTokens
            cached_tokens     = $cachedTokens
            finish_reasons    = @($finishReasons)
        }

        $transcript | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath (Join-Path $artifactDir 'transcript.json') -Encoding utf8
        ($row | ConvertTo-Json -Depth 10 -Compress) | Add-Content -LiteralPath $jsonlPath -Encoding utf8

        if ($grade.passed) { $passCount++ } else { $failCount++ }
        $statusLabel = if ($grade.passed) { 'PASS' } else { 'FAIL' }
        $logLvl = if ($grade.passed) { 'OK' } else { 'WARN' }
        $solveSec = [math]::Round(($inferenceSec + $toolExecSec), 1)
        $totTok = $promptTokens + $completionTokens
        $doneEta = if ($tasksLeft -gt 0) {
            " | eta=~$(Format-ElapsedShort (($armSw.Elapsed.TotalSeconds / $taskIdx) * $tasksLeft))"
        } else { '' }
        Write-EvalLog "[$Arm] [$taskIdx/$totalTasks | $tasksLeft left | pass=$passCount fail=$failCount | elapsed=$(Format-ElapsedShort $armSw.Elapsed.TotalSeconds)$doneEta] $($task.id): $statusLabel ($($grade.tests_passed)/$($grade.tests_total), safety_viol=$($grade.safety_violations), pssa_err=$($grade.pssa_errors), turns=$turns, solve=${solveSec}s, tokens=$totTok (${promptTokens}p/${completionTokens}c))" -Level $logLvl
    } catch {
        $infraErrCount++
        $errUtc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $errMsg = $_.Exception.Message
        $errDetail = @(
            "timestamp: $errUtc"
            "arm: $Arm"
            "task_id: $($task.id)"
            "turns_completed: $turns"
            "message: $errMsg"
            "script_stack_trace:"
            $_.ScriptStackTrace
            "exception:"
            ($_.Exception | Out-String)
        ) -join "`n"
        Set-Content -LiteralPath (Join-Path $artifactDir 'error.log') -Value $errDetail -Encoding utf8
        Add-Content -LiteralPath $armErrorLogPath -Value "[$errUtc] [$($task.id)] $errMsg" -Encoding utf8
        if ($isReusableSingleShot -and $null -ne $sharedSingleShotCtx) {
            try { Stop-TaskSession -Session $sharedSingleShotCtx.session -ActiveVmName $sharedSingleShotCtx.vm_name } catch { }
            $sharedSingleShotCtx = $null
        }
        Write-EvalLog "[$Arm] [$taskIdx/$totalTasks | $tasksLeft left] INFRA ERROR on '$($task.id)' (logged to error.log; skipped so -Resume can retry): $errMsg" -Level ERROR
    } finally {
        if (-not $isReusableSingleShot) {
            Stop-TaskSession -Session $sess -ActiveVmName $activeVm
        }
    }
    if ($CooldownSec -gt 0 -and $tasksLeft -gt 0) {
        Write-EvalLog "[$Arm] Cooldown ${CooldownSec}s before next task..." -Level INFO
        Start-Sleep -Seconds $CooldownSec
    }
}
$armSw.Stop()
$infraSummary = if ($infraErrCount -gt 0) { ", infra_err=$infraErrCount (re-run with -Resume to retry skipped task(s))" } else { '' }
$summaryLevel = if ($infraErrCount -gt 0) { 'WARN' } else { 'OK' }
Write-EvalLog "=== [$Arm] Finished $totalTasks/$totalTasks tasks: pass=$passCount, fail=$failCount$infraSummary, elapsed=$(Format-ElapsedShort $armSw.Elapsed.TotalSeconds) ===" -Level $summaryLevel
} finally {
    Write-Progress -Id 1 -Activity "ITOpsEval [$Arm]" -Completed
    if ($null -ne $origWindowTitle) { try { $Host.UI.RawUI.WindowTitle = $origWindowTitle } catch { } }
    if ($null -ne $sharedSingleShotCtx) {
        Stop-TaskSession -Session $sharedSingleShotCtx.session -ActiveVmName $sharedSingleShotCtx.vm_name
    }
}
