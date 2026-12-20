Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$mPath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$parts = @($mPath -split ';' | Where-Object { $_ })
if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq 'C:\EvalTools\bin' })) {
    $parts += 'C:\EvalTools\bin'
    [Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'Machine')
}
[Environment]::SetEnvironmentVariable('EVAL_EXPORT_DIR', 'C:\EvalTools\out', 'Machine')
