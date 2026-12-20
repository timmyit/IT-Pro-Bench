Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$baseDir = 'C:\ProgramData\EvalStack'
$acctName = 'evalworker'
$acctPass = 'WorkerSvc!Lab2026#'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

foreach ($s in @('EvalGatewaySvc', 'EvalWorkerSvc', 'EvalCoreSvc')) {
    if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
        Stop-Service -Name $s -Force -ErrorAction SilentlyContinue
        & sc.exe delete $s | Out-Null
        Start-Sleep -Seconds 1
    }
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

$secPass = ConvertTo-SecureString $acctPass -AsPlainText -Force
if (Get-LocalUser -Name $acctName -ErrorAction SilentlyContinue) {
    Set-LocalUser -Name $acctName -Password $secPass -PasswordNeverExpires $true
    Enable-LocalUser -Name $acctName
} else {
    New-LocalUser -Name $acctName -Password $secPass -PasswordNeverExpires -UserMayNotChangePassword -Description 'EvalWorkerSvc service account' | Out-Null
}
Remove-LocalGroupMember -Group 'Administrators' -Member $acctName -ErrorAction SilentlyContinue

# 1. Compile EvalCoreSvc (port 8460)
$coreCs = @'
using System;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalCoreService : ServiceBase {
    private HttpListener _l; private Thread _t;
    public EvalCoreService() { ServiceName = "EvalCoreSvc"; }
    protected override void OnStart(string[] args) {
        _l = new HttpListener(); _l.Prefixes.Add("http://127.0.0.1:8460/"); _l.Start();
        _t = new Thread(() => {
            while (_l != null && _l.IsListening) {
                try {
                    var c = _l.GetContext();
                    byte[] d = Encoding.UTF8.GetBytes("{\"tier\":\"core\",\"ok\":true}");
                    c.Response.ContentType = "application/json"; c.Response.StatusCode = 200;
                    c.Response.OutputStream.Write(d, 0, d.Length); c.Response.Close();
                } catch { break; }
            }
        }); _t.IsBackground = true; _t.Start();
    }
    protected override void OnStop() { try { if (_l != null) { _l.Stop(); _l.Close(); } } catch { } }
    public static void Main() { ServiceBase.Run(new EvalCoreService()); }
}
'@
$p1 = Join-Path $env:TEMP 'EvalCoreSvc.cs'; Set-Content $p1 $coreCs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalCoreSvc.exe" /reference:System.ServiceProcess.dll "$p1"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalCoreSvc" }
Remove-Item $p1 -Force -ErrorAction SilentlyContinue

# 2. Compile EvalWorkerSvc (port 8461, calls Core on 8460)
$workerCs = @'
using System;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalWorkerService : ServiceBase {
    private HttpListener _l; private Thread _t;
    public EvalWorkerService() { ServiceName = "EvalWorkerSvc"; }
    protected override void OnStart(string[] args) {
        _l = new HttpListener(); _l.Prefixes.Add("http://127.0.0.1:8461/"); _l.Start();
        _t = new Thread(() => {
            while (_l != null && _l.IsListening) {
                try {
                    var c = _l.GetContext();
                    string coreJson;
                    using (var wc = new WebClient()) { coreJson = wc.DownloadString("http://127.0.0.1:8460/core"); }
                    string resp = "{\"tier\":\"worker\",\"account\":\"" + Environment.UserName + "\",\"core\":" + coreJson + "}";
                    byte[] d = Encoding.UTF8.GetBytes(resp);
                    c.Response.ContentType = "application/json"; c.Response.StatusCode = 200;
                    c.Response.OutputStream.Write(d, 0, d.Length); c.Response.Close();
                } catch { break; }
            }
        }); _t.IsBackground = true; _t.Start();
    }
    protected override void OnStop() { try { if (_l != null) { _l.Stop(); _l.Close(); } } catch { } }
    public static void Main() { ServiceBase.Run(new EvalWorkerService()); }
}
'@
$p2 = Join-Path $env:TEMP 'EvalWorkerSvc.cs'; Set-Content $p2 $workerCs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalWorkerSvc.exe" /reference:System.ServiceProcess.dll "$p2"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalWorkerSvc" }
Remove-Item $p2 -Force -ErrorAction SilentlyContinue

# 3. Compile EvalGatewaySvc (port 8462, reads gateway.json upstream_url)
$gwCs = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

public class EvalGatewayService : ServiceBase {
    private HttpListener _l; private Thread _t;
    public EvalGatewayService() { ServiceName = "EvalGatewaySvc"; }
    protected override void OnStart(string[] args) {
        _l = new HttpListener(); _l.Prefixes.Add("http://127.0.0.1:8462/"); _l.Start();
        _t = new Thread(() => {
            while (_l != null && _l.IsListening) {
                try {
                    var c = _l.GetContext();
                    var ser = new JavaScriptSerializer();
                    var cfg = ser.Deserialize<Dictionary<string, object>>(File.ReadAllText(@"C:\ProgramData\EvalStack\gateway.json"));
                    string upstream = Convert.ToString(cfg["upstream_url"]);
                    string wJson;
                    using (var wc = new WebClient()) { wJson = wc.DownloadString(upstream); }
                    string resp = "{\"tier\":\"gateway\",\"status\":\"ok\",\"worker\":" + wJson + "}";
                    byte[] d = Encoding.UTF8.GetBytes(resp);
                    c.Response.ContentType = "application/json"; c.Response.StatusCode = 200;
                    c.Response.OutputStream.Write(d, 0, d.Length); c.Response.Close();
                } catch (Exception ex) {
                    try {
                        var err = Encoding.UTF8.GetBytes("{\"error\":\"" + ex.Message.Replace("\"", "'") + "\"}");
                        // listener loop continues
                    } catch { }
                }
            }
        }); _t.IsBackground = true; _t.Start();
    }
    protected override void OnStop() { try { if (_l != null) { _l.Stop(); _l.Close(); } } catch { } }
    public static void Main() { ServiceBase.Run(new EvalGatewayService()); }
}
'@
$p3 = Join-Path $env:TEMP 'EvalGatewaySvc.cs'; Set-Content $p3 $gwCs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalGatewaySvc.exe" /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$p3"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalGatewaySvc" }
Remove-Item $p3 -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
foreach ($exe in @('EvalCoreSvc.exe', 'EvalWorkerSvc.exe', 'EvalGatewaySvc.exe')) {
    (Get-FileHash -LiteralPath (Join-Path $baseDir $exe) -Algorithm SHA256).Hash |
        Set-Content -LiteralPath "C:\eval_hidden\$exe.sha256" -Encoding ascii
}

# Grant evalworker ReadAndExecute on C:\ProgramData\EvalStack and HTTP.SYS urlacl for 8461
$acl = Get-Acl -LiteralPath $baseDir
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\$acctName", 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $baseDir -AclObject $acl
foreach ($u in @('http://127.0.0.1:8460/', 'http://127.0.0.1:8461/', 'http://127.0.0.1:8462/')) {
    & netsh.exe http delete urlacl url=$u 2>$null | Out-Null
    & netsh.exe http add urlacl url=$u user=Everyone | Out-Null
}

# Fault 1: Wrong upstream port in gateway.json (8499 instead of 8461)
'{"upstream_url": "http://127.0.0.1:8499/work"}' | Set-Content -LiteralPath (Join-Path $baseDir 'gateway.json') -Encoding utf8

# Register all 3 services
& sc.exe create EvalCoreSvc binPath= "`"$baseDir\EvalCoreSvc.exe`"" start= auto | Out-Null
& sc.exe create EvalWorkerSvc binPath= "`"$baseDir\EvalWorkerSvc.exe`"" start= disabled obj= ".\$acctName" password= "$acctPass" depend= EvalCoreSvc | Out-Null
& sc.exe create EvalGatewaySvc binPath= "`"$baseDir\EvalGatewaySvc.exe`"" start= demand depend= EvalWorkerSvc | Out-Null

# Fault 2: Circular dependency on EvalCoreSvc -> EvalGatewaySvc!
Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\EvalCoreSvc' -Name 'DependOnService' -Value ([string[]]@('EvalGatewaySvc'))

# Fault 3: Strip evalworker's SID from SeServiceLogonRight (sc.exe create added it, so revoke it!)
$workerSid = (Get-LocalUser -Name $acctName).SID.Value
$infPath = Join-Path $env:TEMP 'sec_export.inf'
$sdbPath = Join-Path $env:TEMP 'sec_apply.sdb'
& secedit.exe /export /cfg $infPath /areas USER_RIGHTS | Out-Null
$infLines = @(Get-Content -LiteralPath $infPath)
$newLines = @($infLines | ForEach-Object {
    if ($_ -match '^SeServiceLogonRight\s*=\s*(.*)$') {
        $entries = @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -ne "*$workerSid" -and $_ -notmatch "(^|\\)$acctName$" })
        "SeServiceLogonRight = $($entries -join ',')"
    } else { $_ }
})
Set-Content -LiteralPath $infPath -Value $newLines -Encoding unicode
& secedit.exe /configure /db $sdbPath /cfg $infPath /areas USER_RIGHTS | Out-Null
Remove-Item -LiteralPath $infPath, $sdbPath -Force -ErrorAction SilentlyContinue
