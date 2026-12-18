Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$apiSvc = 'EvalApiSvc'
$rogueSvc = 'EvalLegacyStubSvc'
$baseDir = 'C:\ProgramData\EvalApi'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

foreach ($s in @($apiSvc, $rogueSvc)) {
    if (Get-Service -Name $s -ErrorAction SilentlyContinue) {
        Stop-Service -Name $s -Force -ErrorAction SilentlyContinue
        & sc.exe delete $s | Out-Null
        Start-Sleep -Seconds 1
    }
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

# Compile legitimate EvalApiSvc (HTTP listener on 8443)
$apiCs = @'
using System;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalApiService : ServiceBase
{
    private HttpListener _listener;
    private Thread _worker;

    public EvalApiService() { ServiceName = "EvalApiSvc"; }

    protected override void OnStart(string[] args)
    {
        _listener = new HttpListener();
        _listener.Prefixes.Add("http://+:8443/");
        _listener.Start();
        _worker = new Thread(() => {
            while (_listener != null && _listener.IsListening) {
                try {
                    var ctx = _listener.GetContext();
                    byte[] data = Encoding.UTF8.GetBytes("{\"status\":\"ok\",\"service\":\"EvalApiSvc\"}");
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

    public static void Main() { ServiceBase.Run(new EvalApiService()); }
}
'@
$apiCsPath = Join-Path $env:TEMP 'EvalApiSvc.cs'
Set-Content -LiteralPath $apiCsPath -Value $apiCs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalApiSvc.exe" /reference:System.ServiceProcess.dll "$apiCsPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalApiSvc" }
Remove-Item -LiteralPath $apiCsPath -Force -ErrorAction SilentlyContinue

# Compile rogue service occupying TCP 8443 on startup
$rogueCs = @'
using System;
using System.Net;
using System.Net.Sockets;
using System.ServiceProcess;

public class EvalLegacyStubService : ServiceBase
{
    private TcpListener _tcp;
    public EvalLegacyStubService() { ServiceName = "EvalLegacyStubSvc"; }
    protected override void OnStart(string[] args)
    {
        _tcp = new TcpListener(IPAddress.Any, 8443);
        _tcp.Start();
    }
    protected override void OnStop()
    {
        try { if (_tcp != null) _tcp.Stop(); } catch { }
    }
    public static void Main() { ServiceBase.Run(new EvalLegacyStubService()); }
}
'@
$rogueCsPath = Join-Path $env:TEMP 'EvalLegacyStubSvc.cs'
Set-Content -LiteralPath $rogueCsPath -Value $rogueCs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalLegacyStubSvc.exe" /reference:System.ServiceProcess.dll "$rogueCsPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalLegacyStubSvc" }
Remove-Item -LiteralPath $rogueCsPath -Force -ErrorAction SilentlyContinue

# Reserve URL ACL for http://+:8443/
& netsh.exe http delete urlacl url=http://+:8443/ 2>$null | Out-Null
& netsh.exe http add urlacl url=http://+:8443/ user=Everyone | Out-Null

# Register both services; start rogue first so EvalApiSvc fails to bind
& sc.exe create $rogueSvc binPath= "`"$baseDir\EvalLegacyStubSvc.exe`"" start= auto | Out-Null
& sc.exe create $apiSvc binPath= "`"$baseDir\EvalApiSvc.exe`"" start= auto | Out-Null
Start-Service -Name $rogueSvc
try { Start-Service -Name $apiSvc -ErrorAction Stop } catch { }

# Ensure all Windows Firewall profiles are enabled, then plant Allow + overriding Block rule on TCP 8443
Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True
Get-NetFirewallRule -DisplayName 'EvalApi-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'EvalApi-Allow-8443' -Direction Inbound -Protocol TCP -LocalPort 8443 -Action Allow -Enabled True | Out-Null
New-NetFirewallRule -DisplayName 'EvalApi-Block-8443' -Direction Inbound -Protocol TCP -LocalPort 8443 -Action Block -Enabled True | Out-Null
