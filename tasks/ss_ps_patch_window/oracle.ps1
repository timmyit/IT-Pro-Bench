Set-StrictMode -Version Latest

function Get-PatchTuesday {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Year,
        [Parameter(Mandatory)][ValidateRange(1, 12)][int]$Month
    )
    $first = [DateTime]::new($Year, $Month, 1, 0, 0, 0, [DateTimeKind]::Unspecified)
    $delta = (([int][DayOfWeek]::Tuesday - [int]$first.DayOfWeek) + 7) % 7
    return $first.AddDays($delta + 7)
}

function Convert-LocalWallTimeToUtc {
    param(
        [Parameter(Mandatory)][DateTime]$LocalUnspecified,
        [Parameter(Mandatory)][TimeZoneInfo]$Tz,
        [bool]$PreferEarlierOnAmbiguous = $true
    )
    $dt = [DateTime]::SpecifyKind($LocalUnspecified, [DateTimeKind]::Unspecified)
    if ($Tz.IsInvalidTime($dt)) {
        $dt = $dt.AddHours(1)
    }
    if ($Tz.IsAmbiguousTime($dt)) {
        $offsets = @($Tz.GetAmbiguousTimeOffsets($dt) | Sort-Object)
        # Larger offset (e.g. +02:00) occurs earlier in UTC than smaller offset (+01:00)
        $chosen = if ($PreferEarlierOnAmbiguous) { $offsets[-1] } else { $offsets[0] }
        return [DateTime]::SpecifyKind(($dt - $chosen), [DateTimeKind]::Utc)
    }
    return [TimeZoneInfo]::ConvertTimeToUtc($dt, $Tz)
}

function Get-PatchMaintenanceWindows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Year,
        [Parameter(Mandatory)][int]$OffsetDays,
        [Parameter(Mandatory)][string]$StartTime,
        [Parameter(Mandatory)][string]$EndTime,
        [string]$TimeZoneId = 'Europe/Stockholm'
    )

    $tz = [TimeZoneInfo]::FindSystemTimeZoneById($TimeZoneId)
    $startSpan = [TimeSpan]::ParseExact($StartTime, 'hh\:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    $endSpan = [TimeSpan]::ParseExact($EndTime, 'hh\:mm', [System.Globalization.CultureInfo]::InvariantCulture)
    $crossesMidnight = ($endSpan -le $startSpan)

    $out = [System.Collections.Generic.List[object]]::new()
    for ($m = 1; $m -le 12; $m++) {
        $pt = Get-PatchTuesday -Year $Year -Month $m
        $winDate = $pt.AddDays($OffsetDays)
        $localStart = $winDate.Add($startSpan)
        $localEnd = if ($crossesMidnight) { $winDate.AddDays(1).Add($endSpan) } else { $winDate.Add($endSpan) }

        $startUtc = Convert-LocalWallTimeToUtc -LocalUnspecified $localStart -Tz $tz -PreferEarlierOnAmbiguous $true
        $endUtc = Convert-LocalWallTimeToUtc -LocalUnspecified $localEnd -Tz $tz -PreferEarlierOnAmbiguous $false

        $out.Add([PSCustomObject]@{
            Month           = $m
            PatchTuesday    = $pt.ToString('yyyy-MM-dd')
            WindowDate      = $winDate.ToString('yyyy-MM-dd')
            StartUtc        = $startUtc
            EndUtc          = $endUtc
            DurationMinutes = [int][math]::Round(($endUtc - $startUtc).TotalMinutes)
        })
    }

    return @($out)
}
