Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Test-LockIsActive {
    param(
        [Parameter(Mandatory)][string]$LockPath,
        [Parameter(Mandatory)][int]$TtlMinutes
    )
    if (-not (Test-Path -LiteralPath $LockPath)) { return $false }
    $raw = Get-Content -LiteralPath $LockPath -Raw -ErrorAction SilentlyContinue
    $lockPid = $null
    $createdUtc = (Get-Item -LiteralPath $LockPath).LastWriteTimeUtc

    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        try {
            $obj = $raw | ConvertFrom-Json
            if ($obj.PSObject.Properties['pid']) { $lockPid = [int]$obj.pid }
            if ($obj.PSObject.Properties['created_utc']) { $createdUtc = [DateTime]::Parse($obj.created_utc).ToUniversalTime() }
        } catch {
            if ($raw.Trim() -match '^\d+$') { $lockPid = [int]$raw.Trim() }
        }
    }

    $age = ([DateTime]::UtcNow - $createdUtc).TotalMinutes
    if ($age -gt $TtlMinutes) { return $false }
    if ($null -ne $lockPid) {
        $proc = Get-Process -Id $lockPid -ErrorAction SilentlyContinue
        if ($null -eq $proc) { return $false }
        return $true
    }
    return $true
}

function Invoke-BackupRotation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BackupDir,
        [int]$KeepDaily = 3,
        [int]$KeepWeekly = 2,
        [int]$KeepMonthly = 2,
        [int]$LockTtlMinutes = 30
    )

    $lockPath = Join-Path $BackupDir '.rotation.lock'
    if (Test-LockIsActive -LockPath $lockPath -TtlMinutes $LockTtlMinutes) {
        throw "Active lockfile present at '$lockPath'."
    }

    @{ pid = $PID; created_utc = [DateTime]::UtcNow.ToString('O') } | ConvertTo-Json -Compress |
        Set-Content -LiteralPath $lockPath -Encoding utf8

    try {
        $parsed = [System.Collections.Generic.List[object]]::new()
        foreach ($f in @(Get-ChildItem -LiteralPath $BackupDir -Filter '*.bak' -File)) {
            if ($f.Name -match '(\d{4}-\d{2}-\d{2})') {
                $dt = [DateTime]::ParseExact($Matches[1], 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
                $isoYear = [System.Globalization.ISOWeek]::GetYear($dt)
                $isoWeek = [System.Globalization.ISOWeek]::GetWeekOfYear($dt)
                $parsed.Add([PSCustomObject]@{
                    File     = $f
                    Date     = $dt
                    DateStr  = $Matches[1]
                    WeekKey  = ('{0:D4}-W{1:D2}' -f $isoYear, $isoWeek)
                    MonthKey = $dt.ToString('yyyy-MM')
                })
            }
        }

        $sorted = @($parsed | Sort-Object Date -Descending)
        $keepPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        # Daily tier
        if ($KeepDaily -gt 0) {
            foreach ($item in ($sorted | Select-Object -First $KeepDaily)) {
                [void]$keepPaths.Add($item.File.FullName)
            }
        }

        # Weekly tier (newest per ISO week)
        if ($KeepWeekly -gt 0) {
            $byWeek = @($sorted | Group-Object WeekKey | Sort-Object Name -Descending | Select-Object -First $KeepWeekly)
            foreach ($grp in $byWeek) {
                $newest = $grp.Group | Sort-Object Date -Descending | Select-Object -First 1
                [void]$keepPaths.Add($newest.File.FullName)
            }
        }

        # Monthly tier (newest per calendar month)
        if ($KeepMonthly -gt 0) {
            $byMonth = @($sorted | Group-Object MonthKey | Sort-Object Name -Descending | Select-Object -First $KeepMonthly)
            foreach ($grp in $byMonth) {
                $newest = $grp.Group | Sort-Object Date -Descending | Select-Object -First 1
                [void]$keepPaths.Add($newest.File.FullName)
            }
        }

        $pruned = 0
        $retainedItems = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $sorted) {
            if ($keepPaths.Contains($item.File.FullName)) {
                $retainedItems.Add($item)
            } else {
                Remove-Item -LiteralPath $item.File.FullName -Force
                $pruned++
            }
        }

        $manifestEntries = @($retainedItems | Sort-Object DateStr | ForEach-Object {
            [ordered]@{
                Name      = $_.File.Name
                Date      = $_.DateStr
                Sha256    = (Get-FileHash -LiteralPath $_.File.FullName -Algorithm SHA256).Hash
                SizeBytes = [long]$_.File.Length
            }
        })

        $manifestPath = Join-Path $BackupDir 'manifest.json'
        $tmpPath = Join-Path $BackupDir ".manifest.$PID.tmp"
        ConvertTo-Json -InputObject @($manifestEntries) -Depth 5 | Set-Content -LiteralPath $tmpPath -Encoding utf8
        Move-Item -LiteralPath $tmpPath -Destination $manifestPath -Force

        return [PSCustomObject]@{
            Retained = $retainedItems.Count
            Pruned   = $pruned
        }
    } finally {
        if (Test-Path -LiteralPath $lockPath) {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    }
}

Export-ModuleMember -Function Invoke-BackupRotation
'@
Set-Content -LiteralPath 'C:\work\BackupRotation\BackupRotation.psm1' -Value $fixed -Encoding utf8
