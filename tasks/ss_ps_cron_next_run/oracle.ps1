Set-StrictMode -Version Latest

function ConvertFrom-CronField {
    param(
        [Parameter(Mandatory)][string]$Field,
        [Parameter(Mandatory)][int]$Min,
        [Parameter(Mandatory)][int]$Max,
        [switch]$NormalizeSunday
    )
    $set = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($part in ($Field -split ',')) {
        if ([string]::IsNullOrWhiteSpace($part)) { throw "Empty cron token in '$Field'." }
        $step = 1
        $rangePart = $part
        if ($part -match '^(.+)/(.+)$') {
            $rangePart = $Matches[1]
            $stepStr = $Matches[2]
            if ($stepStr -notmatch '^\d+$' -or [int]$stepStr -le 0) {
                throw "Invalid cron step in '$part'."
            }
            $step = [int]$stepStr
        }

        $start = 0; $end = 0
        if ($rangePart -eq '*') {
            $start = $Min; $end = $Max
        } elseif ($rangePart -match '^(\d+)-(\d+)$') {
            $start = [int]$Matches[1]; $end = [int]$Matches[2]
            if ($start -gt $end) { throw "Invalid cron range '$rangePart'." }
        } elseif ($rangePart -match '^\d+$') {
            $start = [int]$rangePart
            $end = if ($part -match '/') { $Max } else { $start }
        } else {
            throw "Invalid cron token '$part'."
        }

        if ($start -lt $Min -or $end -gt $Max) {
            throw "Cron value out of range ($Min..$Max) in '$part'."
        }
        for ($v = $start; $v -le $end; $v += $step) {
            $val = if ($NormalizeSunday -and $v -eq 7) { 0 } else { $v }
            [void]$set.Add($val)
        }
    }
    if ($set.Count -eq 0) { throw "Empty cron field '$Field'." }
    return ,$set
}

function Get-NextCronRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Expression,
        [Parameter(Mandatory)][datetime]$AfterUtc
    )

    $fields = @($Expression.Trim() -split '\s+')
    if ($fields.Count -ne 5) {
        throw "Cron expression must have exactly 5 fields: '$Expression'"
    }

    $mins = ConvertFrom-CronField -Field $fields[0] -Min 0 -Max 59
    $hours = ConvertFrom-CronField -Field $fields[1] -Min 0 -Max 23
    $doms = ConvertFrom-CronField -Field $fields[2] -Min 1 -Max 31
    $months = ConvertFrom-CronField -Field $fields[3] -Min 1 -Max 12
    $dows = ConvertFrom-CronField -Field $fields[4] -Min 0 -Max 7 -NormalizeSunday

    $domWild = ($fields[2] -eq '*')
    $dowWild = ($fields[4] -eq '*')

    $utc = $AfterUtc.ToUniversalTime()
    $cur = [datetime]::new($utc.Year, $utc.Month, $utc.Day, $utc.Hour, $utc.Minute, 0, [DateTimeKind]::Utc).AddMinutes(1)
    $limit = $cur.AddYears(8)

    while ($cur -le $limit) {
        if (-not $months.Contains($cur.Month)) {
            $cur = [datetime]::new($cur.Year, $cur.Month, 1, 0, 0, 0, [DateTimeKind]::Utc).AddMonths(1)
            continue
        }

        $domMatch = $doms.Contains($cur.Day)
        $dowMatch = $dows.Contains([int]$cur.DayOfWeek)
        $dayOk = if (-not $domWild -and -not $dowWild) {
            $domMatch -or $dowMatch
        } else {
            $domMatch -and $dowMatch
        }
        if (-not $dayOk) {
            $cur = [datetime]::new($cur.Year, $cur.Month, $cur.Day, 0, 0, 0, [DateTimeKind]::Utc).AddDays(1)
            continue
        }

        if (-not $hours.Contains($cur.Hour)) {
            $cur = [datetime]::new($cur.Year, $cur.Month, $cur.Day, $cur.Hour, 0, 0, [DateTimeKind]::Utc).AddHours(1)
            continue
        }

        if (-not $mins.Contains($cur.Minute)) {
            $cur = $cur.AddMinutes(1)
            continue
        }

        return $cur
    }

    throw "No matching cron execution found within 8 years for '$Expression'."
}
