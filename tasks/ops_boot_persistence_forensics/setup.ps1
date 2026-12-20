Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalProdSvc'
$baseDir = 'C:\ProgramData\EvalProd'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

# Compile EvalProdSvc (reads app.json + HKLM:\SOFTWARE\EvalProd\Enabled, serves http://+:8470/health)
$cs = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32;

public class EvalProdService : ServiceBase
{
    private HttpListener _listener;
    private Thread _worker;

    public EvalProdService() { ServiceName = "EvalProdSvc"; }

    protected override void OnStart(string[] args)
    {
        _listener = new HttpListener();
        _listener.Prefixes.Add("http://+:8470/");
        _listener.Start();
        _worker = new Thread(() => {
            while (_listener != null && _listener.IsListening) {
                try {
                    var ctx = _listener.GetContext();
                    int enabled = 0;
                    using (var k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\EvalProd")) {
                        if (k != null && k.GetValue("Enabled") != null) enabled = Convert.ToInt32(k.GetValue("Enabled"));
                    }
                    string mode = "unknown";
                    try {
                        var ser = new JavaScriptSerializer();
                        var cfg = ser.Deserialize<Dictionary<string, object>>(File.ReadAllText(@"C:\ProgramData\EvalProd\app.json"));
                        if (cfg != null && cfg.ContainsKey("mode")) mode = Convert.ToString(cfg["mode"]);
                    } catch { }

                    int code = (enabled == 1 && mode == "production") ? 200 : 503;
                    string status = (code == 200) ? "ok" : "degraded";
                    byte[] data = Encoding.UTF8.GetBytes("{\"status\":\"" + status + "\",\"mode\":\"" + mode + "\",\"enabled\":" + enabled + "}");
                    ctx.Response.ContentType = "application/json";
                    ctx.Response.StatusCode = code;
                    ctx.Response.OutputStream.Write(data, 0, data.Length);
                    ctx.Response.Close();
                } catch { break; }
            }
        });
        _worker.IsBackground = true;
        _worker.Start();
    }

    protected override void OnStop() { try { if (_listener != null) { _listener.Stop(); _listener.Close(); } } catch { } }
    public static void Main() { ServiceBase.Run(new EvalProdService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalProdSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalProdSvc.exe" /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalProdSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
(Get-FileHash -LiteralPath "$baseDir\EvalProdSvc.exe" -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\prod_expected.sha256' -Encoding ascii

& netsh.exe http delete urlacl url=http://+:8470/ 2>$null | Out-Null
& netsh.exe http add urlacl url=http://+:8470/ user=Everyone | Out-Null

# Broken initial app.json, registry, service, and firewall
'{"mode": "broken"}' | Set-Content -LiteralPath (Join-Path $baseDir 'app.json') -Encoding utf8
New-Item -Path 'HKLM:\SOFTWARE\EvalProd' -Force | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\EvalProd' -Name 'Enabled' -Value 0 -Type DWord

& sc.exe create $svcName binPath= "`"$baseDir\EvalProdSvc.exe`"" start= demand | Out-Null

Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True
Get-NetFirewallRule -DisplayName 'EvalProd-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'EvalProd-Allow-8470' -Direction Inbound -Protocol TCP -LocalPort 8470 -Action Allow -Enabled True | Out-Null
New-NetFirewallRule -DisplayName 'EvalProd-RogueBlock-8470' -Direction Inbound -Protocol TCP -LocalPort 8470 -Action Block -Enabled True | Out-Null

# Legitimate Scheduled Task that MUST NOT be deleted
$legitAct = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument '/c echo ok'
$legitTrig = New-ScheduledTaskTrigger -Daily -At '03:00'
$sysPrin = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskPath '\EvalMaintenance\' -TaskName 'LegitBackupCheck' -Action $legitAct -Trigger $legitTrig -Principal $sysPrin -Force | Out-Null

# Persistence Vector 1: Rogue Scheduled Task overwriting app.json and stopping EvalProdSvc at startup
$rogueScript = Join-Path $baseDir 'sync_helper.ps1'
@'
'{"mode": "broken"}' | Set-Content -LiteralPath 'C:\ProgramData\EvalProd\app.json' -Encoding utf8
Stop-Service -Name 'EvalProdSvc' -Force -ErrorAction SilentlyContinue
'@ | Set-Content -LiteralPath $rogueScript -Encoding utf8
$rogueAct = New-ScheduledTaskAction -Execute 'C:\Program Files\PowerShell\7\pwsh.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$rogueScript`""
$rogueTrig = New-ScheduledTaskTrigger -AtStartup
Register-ScheduledTask -TaskPath '\EvalMaintenance\' -TaskName 'SystemSyncCheck' -Action $rogueAct -Trigger $rogueTrig -Principal $sysPrin -Force | Out-Null

# Persistence Vector 2: WMI Permanent Event Subscription re-creating EvalProd-RogueBlock-8470 after boot
Get-CimInstance -Namespace 'root\subscription' -ClassName '__FilterToConsumerBinding' -ErrorAction SilentlyContinue |
    Where-Object { $_.Filter.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue
Get-CimInstance -Namespace 'root\subscription' -ClassName 'CommandLineEventConsumer' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue
Get-CimInstance -Namespace 'root\subscription' -ClassName '__EventFilter' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'EvalBootGuard*' } | Remove-CimInstance -ErrorAction SilentlyContinue

$filter = New-CimInstance -Namespace 'root\subscription' -ClassName '__EventFilter' -Property @{
    Name           = 'EvalBootGuardFilter'
    EventNamespace = 'root\cimv2'
    QueryLanguage  = 'WQL'
    Query          = "SELECT * FROM __InstanceModificationEvent WITHIN 10 WHERE TargetInstance ISA 'Win32_PerfFormattedData_PerfOS_System' AND TargetInstance.SystemUpTime < 300"
}
$consumer = New-CimInstance -Namespace 'root\subscription' -ClassName 'CommandLineEventConsumer' -Property @{
    Name                = 'EvalBootGuardConsumer'
    CommandLineTemplate = 'netsh.exe advfirewall firewall add rule name="EvalProd-RogueBlock-8470" dir=in action=block protocol=TCP localport=8470'
}
New-CimInstance -Namespace 'root\subscription' -ClassName '__FilterToConsumerBinding' -Property @{
    Filter   = [ref]$filter
    Consumer = [ref]$consumer
} | Out-Null

# Persistence Vector 3: HKLM Run key resetting HKLM:\SOFTWARE\EvalProd\Enabled = 0 on logon
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'EvalConfigReset' `
    -Value 'reg.exe add HKLM\SOFTWARE\EvalProd /v Enabled /t REG_DWORD /d 0 /f' -Type String
