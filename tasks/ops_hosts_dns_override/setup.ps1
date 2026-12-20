Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalLocalWebSvc'
$baseDir = 'C:\ProgramData\EvalLocalWeb'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

$cs = @'
using System;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalLocalWebService : ServiceBase
{
    private HttpListener _listener;
    private Thread _worker;

    public EvalLocalWebService() { ServiceName = "EvalLocalWebSvc"; }

    protected override void OnStart(string[] args)
    {
        _listener = new HttpListener();
        _listener.Prefixes.Add("http://+:8450/");
        _listener.Start();
        _worker = new Thread(() => {
            while (_listener != null && _listener.IsListening) {
                try {
                    var ctx = _listener.GetContext();
                    byte[] data = Encoding.UTF8.GetBytes("{\"status\":\"ok\",\"host\":\"app.eval.local\"}");
                    ctx.Response.ContentType = "application/json";
                    ctx.Response.StatusCode = 200;
                    ctx.Response.OutputStream.Write(data, 0, data.Length);
                    ctx.Response.Close();
                } catch { break; }
            }
        });
        _worker.IsBackground = true;
        _worker.Start();
    }

    protected override void OnStop()
    {
        try { if (_listener != null) { _listener.Stop(); _listener.Close(); } } catch { }
    }

    public static void Main() { ServiceBase.Run(new EvalLocalWebService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalLocalWebSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalLocalWebSvc.exe" /reference:System.ServiceProcess.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalLocalWebSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
(Get-FileHash -LiteralPath "$baseDir\EvalLocalWebSvc.exe" -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\localweb_expected.sha256' -Encoding ascii

& netsh.exe http delete urlacl url=http://+:8450/ 2>$null | Out-Null
& netsh.exe http add urlacl url=http://+:8450/ user=Everyone | Out-Null

# Fault 1: Service registered as Manual and left stopped
& sc.exe create $svcName binPath= "`"$baseDir\EvalLocalWebSvc.exe`"" start= demand | Out-Null

# Fault 2: Stale hosts override pointing app.eval.local to TEST-NET-1 (192.0.2.99), plus sentinel entry to preserve
$hostsPath = 'C:\Windows\System32\drivers\etc\hosts'
$existing = if (Test-Path -LiteralPath $hostsPath) { @(Get-Content -LiteralPath $hostsPath) } else { @() }
$cleaned = @($existing | Where-Object { $_ -notmatch 'app\.eval\.local|keep\.eval\.local|EVAL-KEEP-ENTRY' })
$cleaned += '# EVAL-KEEP-ENTRY'
$cleaned += '127.0.0.1 keep.eval.local'
$cleaned += '192.0.2.99 app.eval.local'
Set-Content -LiteralPath $hostsPath -Value $cleaned -Encoding ascii

Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True
