Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-InventoryClean {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InputPath,
        [Parameter(Mandatory)][string]$OutputPath
    )

    $rows = @(Import-Csv -LiteralPath $InputPath)
    $byHost = @{}

    foreach ($row in $rows) {
        if ([string]$row.Status -ine 'Active') { continue }
        $hostKey = ([string]$row.Hostname).Trim().ToUpperInvariant()
        if ([string]::IsNullOrWhiteSpace($hostKey)) { continue }
        $ts = [DateTimeOffset]::Parse([string]$row.LastSeen, [System.Globalization.CultureInfo]::InvariantCulture)

        $norm = [PSCustomObject]@{
            Hostname = $hostKey
            Status   = ([string]$row.Status).Trim()
            Owner    = ([string]$row.Owner).Trim()
            LastSeen = ([string]$row.LastSeen).Trim()
            _ts      = $ts
        }

        if (-not $byHost.ContainsKey($hostKey) -or $norm._ts -gt $byHost[$hostKey]._ts) {
            $byHost[$hostKey] = $norm
        }
    }

    $result = @($byHost.Keys | Sort-Object | ForEach-Object {
        $x = $byHost[$_]
        [PSCustomObject]@{
            Hostname = $x.Hostname
            Status   = $x.Status
            Owner    = $x.Owner
            LastSeen = $x.LastSeen
        }
    })

    $outDir = Split-Path -Parent $OutputPath
    if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    }
    $result | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding utf8

    return [PSCustomObject]@{
        InputCount  = $rows.Count
        OutputCount = $result.Count
    }
}

Export-ModuleMember -Function Invoke-InventoryClean
'@
Set-Content -LiteralPath 'C:\work\InvCleaner\InvCleaner.psm1' -Value $fixed -Encoding utf8
