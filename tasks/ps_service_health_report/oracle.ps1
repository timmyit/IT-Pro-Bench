Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Export-ServiceHealthReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InputJsonPath,
        [Parameter(Mandatory)][string]$OutputJsonPath
    )

    $snap = Get-Content -LiteralPath $InputJsonPath -Raw | ConvertFrom-Json -Depth 15
    $svcs = @(if ($snap.PSObject.Properties['services'] -and $null -ne $snap.services) { $snap.services })
    $healthy = @($svcs | Where-Object { ([string]$_.status) -ieq 'Running' })
    $unhealthy = @($svcs | Where-Object { ([string]$_.status) -ine 'Running' })

    $report = [ordered]@{
        total           = $svcs.Count
        healthy_count   = $healthy.Count
        unhealthy_count = $unhealthy.Count
        unhealthy_names = @($unhealthy | ForEach-Object { [string]$_.name } | Sort-Object)
        details         = $svcs
    }
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputJsonPath -Encoding utf8
    return [PSCustomObject]$report
}

Export-ModuleMember -Function Export-ServiceHealthReport
'@
Set-Content -LiteralPath 'C:\work\HealthReport\HealthReport.psm1' -Value $fixed -Encoding utf8
