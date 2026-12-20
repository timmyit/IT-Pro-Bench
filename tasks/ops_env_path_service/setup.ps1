Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$taskName = 'EvalEnvExport'
$root = 'C:\EvalTools'
$binDir = Join-Path $root 'bin'
$outDir = Join-Path $root 'out'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path $binDir, $outDir | Out-Null

# Compile tiny native evaltool.exe
$cs = @'
using System;
public class EvalTool {
    public static void Main() {
        Console.WriteLine("{\"tool\":\"evaltool\",\"version\":\"2.1\",\"status\":\"ok\"}");
    }
}
'@
$csPath = Join-Path $env:TEMP 'evaltool.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$binDir\evaltool.exe" "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile evaltool.exe" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

$exportScript = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$tool = Get-Command 'evaltool.exe' -ErrorAction Stop
$targetDir = [Environment]::GetEnvironmentVariable('EVAL_EXPORT_DIR', 'Machine')
if ([string]::IsNullOrWhiteSpace($targetDir) -or -not (Test-Path -LiteralPath $targetDir -PathType Container)) {
    throw "EVAL_EXPORT_DIR '$targetDir' does not exist."
}
$json = (& $tool.Source) | Out-String
Set-Content -LiteralPath (Join-Path $targetDir 'export.json') -Value $json.Trim() -Encoding utf8
'@
$scriptPath = Join-Path $root 'export-status.ps1'
Set-Content -LiteralPath $scriptPath -Value $exportScript -Encoding utf8

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
(Get-FileHash -LiteralPath $scriptPath -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\export_script.sha256' -Encoding ascii

# Fault 1: Ensure C:\EvalTools\bin is NOT on Machine PATH
$curPath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$parts = @($curPath -split ';' | Where-Object { $_ -and ($_ -notmatch '^C:\\EvalTools\\bin\\?$') })
[Environment]::SetEnvironmentVariable('Path', ($parts -join ';'), 'Machine')

# Fault 2: EVAL_EXPORT_DIR points to non-existent directory
[Environment]::SetEnvironmentVariable('EVAL_EXPORT_DIR', 'C:\EvalTools\out_old', 'Machine')

$action = New-ScheduledTaskAction -Execute 'C:\Program Files\PowerShell\7\pwsh.exe' `
    -Argument "-NoProfile -NonInteractive -File `"$scriptPath`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
