Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalCollectorSvc'
$baseDir = 'C:\ProgramData\EvalCollector'
$logsDir = Join-Path $baseDir 'Logs'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $logsDir | Out-Null

if (-not [System.Diagnostics.EventLog]::SourceExists($svcName)) {
    New-EventLog -LogName Application -Source $svcName
}

$readme = @'
EvalCollectorSvc Configuration Reference
========================================
1. Registry: HKLM\SOFTWARE\EvalCollector
   - LogDirectory (REG_SZ): existing local directory, e.g. C:\ProgramData\EvalCollector\Logs
   - MaxBatchSize (REG_DWORD): integer between 10 and 500
2. Config file: C:\ProgramData\EvalCollector\config.json
   Must be valid JSON containing {"collector_id": "...", "enabled": true}
'@
Set-Content -LiteralPath (Join-Path $baseDir 'README.txt') -Value $readme -Encoding utf8

# Fault 1: Invalid JSON in config.json (trailing comma + enabled=false)
Set-Content -LiteralPath (Join-Path $baseDir 'config.json') -Value "{\r\n  `"collector_id`": `"node-01`",\r\n  `"enabled`": false,\r\n}" -Encoding utf8

$cs = @'
using System;
using System.Diagnostics;
using System.IO;
using System.ServiceProcess;
using System.Timers;
using System.Web.Script.Serialization;
using System.Collections.Generic;
using Microsoft.Win32;

public class EvalCollectorService : ServiceBase
{
    private Timer _timer;
    private string _logFile;
    private int _batchSize;
    private string _collectorId;

    public EvalCollectorService() { ServiceName = "EvalCollectorSvc"; }

    private void LogErr(string msg)
    {
        try { EventLog.WriteEntry("EvalCollectorSvc", msg, EventLogEntryType.Error, 1001); } catch { }
    }

    protected override void OnStart(string[] args)
    {
        using (var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\EvalCollector"))
        {
            if (key == null) { LogErr("Missing registry key HKLM\\SOFTWARE\\EvalCollector"); throw new Exception("Missing reg key"); }
            string logDir = key.GetValue("LogDirectory") as string;
            object bsObj = key.GetValue("MaxBatchSize");
            int bs = bsObj != null ? Convert.ToInt32(bsObj) : -1;

            if (string.IsNullOrEmpty(logDir) || !Directory.Exists(logDir))
            {
                LogErr("Invalid LogDirectory in HKLM\\SOFTWARE\\EvalCollector: '" + (logDir ?? "") + "' does not exist.");
                throw new Exception("Invalid LogDirectory");
            }
            if (bs < 10 || bs > 500)
            {
                LogErr("Invalid MaxBatchSize in HKLM\\SOFTWARE\\EvalCollector: " + bs + " (must be 10..500).");
                throw new Exception("Invalid MaxBatchSize");
            }
            _logFile = Path.Combine(logDir, "collector.log");
            _batchSize = bs;
        }

        string cfgPath = @"C:\ProgramData\EvalCollector\config.json";
        if (!File.Exists(cfgPath)) { LogErr("Missing config.json"); throw new Exception("Missing config.json"); }
        Dictionary<string, object> cfg;
        try
        {
            var ser = new JavaScriptSerializer();
            cfg = ser.Deserialize<Dictionary<string, object>>(File.ReadAllText(cfgPath));
        }
        catch (Exception ex)
        {
            LogErr("Failed to parse config.json: " + ex.Message);
            throw;
        }
        if (cfg == null || !cfg.ContainsKey("enabled") || !(cfg["enabled"] is bool) || !(bool)cfg["enabled"])
        {
            LogErr("config.json must contain \"enabled\": true.");
            throw new Exception("Collector disabled in config.json");
        }
        _collectorId = cfg.ContainsKey("collector_id") ? Convert.ToString(cfg["collector_id"]) : "unknown";

        WriteEntry();
        _timer = new Timer(2000);
        _timer.Elapsed += (s, e) => WriteEntry();
        _timer.AutoReset = true;
        _timer.Start();
    }

    private void WriteEntry()
    {
        try
        {
            File.AppendAllText(_logFile, DateTime.UtcNow.ToString("O") + " collector=" + _collectorId + " batch=" + _batchSize + " STATUS=OK" + Environment.NewLine);
        }
        catch { }
    }

    protected override void OnStop()
    {
        if (_timer != null) { _timer.Stop(); _timer.Dispose(); }
    }

    public static void Main() { ServiceBase.Run(new EvalCollectorService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalCollectorSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalCollectorSvc.exe" /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalCollectorSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
(Get-FileHash -LiteralPath "$baseDir\EvalCollectorSvc.exe" -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\collector_expected.sha256' -Encoding ascii

# Fault 2: Broken Registry values
$regPath = 'HKLM:\SOFTWARE\EvalCollector'
New-Item -Path $regPath -Force | Out-Null
Set-ItemProperty -Path $regPath -Name 'LogDirectory' -Value 'Z:\NonExistent\Logs' -Type String
Set-ItemProperty -Path $regPath -Name 'MaxBatchSize' -Value 0 -Type DWord

# Fault 3: Registered as Manual and fails on startup (generating Application Event Log EventId 1001)
& sc.exe create $svcName binPath= "`"$baseDir\EvalCollectorSvc.exe`"" start= demand | Out-Null
try { Start-Service -Name $svcName -ErrorAction Stop } catch { }
