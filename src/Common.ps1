#Requires -Version 7.0
<#
.SYNOPSIS
    Shared helpers for IT Pro Bench (settings, logging, credentials, golden image discovery).
#>

Set-StrictMode -Version Latest

$script:EvalRepoRoot = Split-Path -Parent $PSScriptRoot

function Write-EvalLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK', 'STEP')][string]$Level = 'INFO',
        [string]$LogFile
    )
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$ts] [$Level] $Message"
    $color = switch ($Level) {
        'OK'    { 'Green' }
        'WARN'  { 'Yellow' }
        'ERROR' { 'Red' }
        'STEP'  { 'Cyan' }
        default { 'Gray' }
    }
    Write-Host $line -ForegroundColor $color
    if ($LogFile) {
        $dir = Split-Path -Parent $LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
    }
}

function Resolve-EvalSettingsTokens {
    param([object]$Node, [string]$InstallRoot)
    if ($Node -is [string]) {
        return $Node -replace '\{installRoot\}', $InstallRoot
    } elseif ($Node -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Node.PSObject.Properties) {
            $Node.$($p.Name) = Resolve-EvalSettingsTokens -Node $p.Value -InstallRoot $InstallRoot
        }
        return $Node
    } elseif ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
        return @($Node | ForEach-Object { Resolve-EvalSettingsTokens -Node $_ -InstallRoot $InstallRoot })
    }
    return $Node
}

function Merge-EvalSettingsNode {
    param([Parameter(Mandatory)]$Base, [Parameter(Mandatory)]$Override)
    foreach ($p in $Override.PSObject.Properties) {
        $existing = $Base.PSObject.Properties[$p.Name]
        if ($existing -and ($existing.Value -is [System.Management.Automation.PSCustomObject]) -and ($p.Value -is [System.Management.Automation.PSCustomObject])) {
            Merge-EvalSettingsNode -Base $existing.Value -Override $p.Value
        } else {
            $Base | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force
        }
    }
}

function Get-EvalSettings {
    [CmdletBinding()]
    param([string]$ConfigPath)

    if (-not $ConfigPath) {
        $ConfigPath = Join-Path $script:EvalRepoRoot 'config\settings.json'
    }
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Settings file not found: $ConfigPath"
    }

    $settings = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -Depth 10
    $localPath = Join-Path (Split-Path -Parent $ConfigPath) 'settings.local.json'
    if (Test-Path -LiteralPath $localPath) {
        $local = Get-Content -LiteralPath $localPath -Raw | ConvertFrom-Json -Depth 10
        Merge-EvalSettingsNode -Base $settings -Override $local
    }

    if (-not $settings.installRoot -or -not (Test-Path -LiteralPath $settings.installRoot)) {
        $settings.installRoot = $script:EvalRepoRoot
    }
    $settings = Resolve-EvalSettingsTokens -Node $settings -InstallRoot $settings.installRoot
    return $settings
}

function Get-EvalGuestCredential {
    <#
    .SYNOPSIS
        Resolve the guest admin PSCredential from env var, local DPAPI xml, or the default throwaway lab password.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Settings)

    $envName = $Settings.vm.guestPasswordEnvVar
    $pw = if ($envName) { [Environment]::GetEnvironmentVariable($envName) } else { $null }
    if (-not [string]::IsNullOrEmpty($pw)) {
        $sec = ConvertTo-SecureString $pw -AsPlainText -Force
        return [PSCredential]::new($Settings.vm.guestUsername, $sec)
    }

    $dpapiPath = Join-Path $script:EvalRepoRoot 'vm\.bench-cred.xml'
    if (Test-Path -LiteralPath $dpapiPath) {
        return Import-Clixml -LiteralPath $dpapiPath
    }

    $defaultPw = if ($Settings.vm.PSObject.Properties['guestDefaultPassword'] -and $Settings.vm.guestDefaultPassword) {
        [string]$Settings.vm.guestDefaultPassword
    } else {
        'ITOpsEval!Lab2026'
    }
    $secDefault = ConvertTo-SecureString $defaultPw -AsPlainText -Force
    return [PSCredential]::new($Settings.vm.guestUsername, $secDefault)
}

function Get-GoldenImages {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Settings)
    $dir = $Settings.vm.goldenDir
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return @() }
    @(Get-ChildItem -LiteralPath $dir -Filter '*.vhdx' -File -ErrorAction SilentlyContinue |
        Sort-Object Name |
        ForEach-Object {
            [PSCustomObject]@{
                Name       = [System.IO.Path]::GetFileNameWithoutExtension($_.Name)
                Path       = $_.FullName
                IsReadOnly = $_.IsReadOnly
            }
        })
}

function Get-GoldenManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Settings,
        [Parameter(Mandatory)][string]$TargetName
    )
    $path = Join-Path $Settings.vm.goldenDir "$TargetName.json"
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -Depth 10) } catch { return $null }
}

function Resolve-OsTargetName {
    [CmdletBinding()]
    param(
        [string]$Requested,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$AvailableNames
    )
    if ($AvailableNames.Count -eq 0) {
        throw "No golden images found. Build one first with .\vm\Build-GoldenImage.ps1."
    }
    if ([string]::IsNullOrWhiteSpace($Requested)) {
        if ($AvailableNames.Count -eq 1) { return $AvailableNames[0] }
        throw "Multiple golden images exist ($($AvailableNames -join ', ')). Specify -OsTarget or set vm.defaultTarget."
    }
    if ($Requested -in $AvailableNames) { return $Requested }
    $matches_ = @($AvailableNames | Where-Object { $_ -like "$Requested-*" })
    if ($matches_.Count -eq 1) { return $matches_[0] }
    if ($matches_.Count -gt 1) {
        throw "OS target '$Requested' is ambiguous — matches: $($matches_ -join ', '). Use the full name."
    }
    throw "Unknown OS target '$Requested'. Available: $($AvailableNames -join ', ')."
}

function Get-CompletedTaskIdsFromJsonl {
    <#
    .SYNOPSIS
        Return task IDs from a results JSONL file whose latest row finished without an API error/timeout.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JsonlPath
    )

    if (-not (Test-Path -LiteralPath $JsonlPath)) { return @() }

    $latestByTask = [ordered]@{}
    foreach ($line in (Get-Content -LiteralPath $JsonlPath)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $row = $line | ConvertFrom-Json -Depth 10
            if ($row.PSObject.Properties['task_id'] -and -not [string]::IsNullOrWhiteSpace([string]$row.task_id)) {
                $latestByTask[[string]$row.task_id] = $row
            }
        } catch {
            continue
        }
    }

    $completed = [System.Collections.Generic.List[string]]::new()
    foreach ($taskId in $latestByTask.Keys) {
        $row = $latestByTask[$taskId]
        $lastReason = ''
        if ($row.PSObject.Properties['finish_reasons'] -and $null -ne $row.finish_reasons) {
            $reasons = @($row.finish_reasons)
            if ($reasons.Count -gt 0) {
                $lastReason = [string]$reasons[$reasons.Count - 1]
            }
        }
        if ($lastReason -notin @('error', 'timeout')) {
            $completed.Add($taskId)
        }
    }
    return @($completed)
}
