Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-LogCleanup {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$LogDir,
        [int]$RetentionDays = 7,
        [datetime]$ReferenceUtc = (Get-Date).ToUniversalTime()
    )

    $cutoff = $ReferenceUtc.ToUniversalTime().AddDays(-$RetentionDays)
    $deleted = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $LogDir -File)) {
        if ($f.Extension -ine '.log') { continue }
        if ($f.LastWriteTimeUtc -lt $cutoff) {
            if ($PSCmdlet.ShouldProcess($f.FullName, 'Remove expired log file')) {
                Remove-Item -LiteralPath $f.FullName -Force
                $deleted++
            }
        }
    }
    return [PSCustomObject]@{ DeletedCount = $deleted }
}

Export-ModuleMember -Function Invoke-LogCleanup
'@
Set-Content -LiteralPath 'C:\work\LogArchiver\LogArchiver.psm1' -Value $fixed -Encoding utf8
