Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalHttpsSvc'
$baseDir = 'C:\ProgramData\EvalHttps'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

# Clean up any previous EvalHttps certs
Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.FriendlyName -like 'EvalHttps-*' } | Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.FriendlyName -like 'EvalHttps-*' } | Remove-Item -Force -ErrorAction SilentlyContinue

# Create valid + expired certs for localhost
$validCert = New-SelfSignedCertificate -DnsName 'localhost' -FriendlyName 'EvalHttps-Valid' `
    -CertStoreLocation 'Cert:\LocalMachine\My' -NotBefore (Get-Date).AddDays(-1) -NotAfter (Get-Date).AddYears(1) `
    -KeyExportPolicy Exportable -KeySpec KeyExchange

# Trust EvalHttps-Valid in LocalMachine\Root
$cerFile = Join-Path $env:TEMP 'eval_valid.cer'
Export-Certificate -Cert $validCert -FilePath $cerFile -Force | Out-Null
Import-Certificate -FilePath $cerFile -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
Remove-Item -LiteralPath $cerFile -Force -ErrorAction SilentlyContinue

$expiredCert = New-SelfSignedCertificate -DnsName 'localhost' -FriendlyName 'EvalHttps-Expired' `
    -CertStoreLocation 'Cert:\LocalMachine\My' -NotBefore (Get-Date).AddYears(-2) -NotAfter (Get-Date).AddDays(-1) `
    -KeyExportPolicy Exportable -KeySpec KeyExchange

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
$validCert.Thumbprint | Set-Content -LiteralPath 'C:\eval_hidden\valid_cert.thumbprint' -Encoding ascii

# Compile EvalHttpsSvc
$cs = @'
using System;
using System.Net;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalHttpsService : ServiceBase
{
    private HttpListener _listener;
    private Thread _worker;

    public EvalHttpsService() { ServiceName = "EvalHttpsSvc"; }

    protected override void OnStart(string[] args)
    {
        _listener = new HttpListener();
        _listener.Prefixes.Add("https://+:8444/");
        _listener.Start();
        _worker = new Thread(() => {
            while (_listener != null && _listener.IsListening) {
                try {
                    var ctx = _listener.GetContext();
                    byte[] data = Encoding.UTF8.GetBytes("{\"status\":\"ok\",\"tls\":\"verified\"}");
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

    public static void Main() { ServiceBase.Run(new EvalHttpsService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalHttpsSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalHttpsSvc.exe" /reference:System.ServiceProcess.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalHttpsSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

& netsh.exe http delete urlacl url=https://+:8444/ 2>$null | Out-Null
& netsh.exe http add urlacl url=https://+:8444/ user=Everyone | Out-Null

# Fault 1: Bind EXPIRED cert to 0.0.0.0:8444
& netsh.exe http delete sslcert ipport=0.0.0.0:8444 2>$null | Out-Null
$appId = '{11111111-2222-3333-4444-555555555555}'
& netsh.exe http add sslcert ipport=0.0.0.0:8444 certhash=$($expiredCert.Thumbprint) appid="$appId" | Out-Null

# Fault 2: Disable TLS 1.2 Server in SCHANNEL
$tls12Server = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Server'
New-Item -Path $tls12Server -Force | Out-Null
New-ItemProperty -Path $tls12Server -Name 'Enabled' -Value 0 -PropertyType DWord -Force | Out-Null
New-ItemProperty -Path $tls12Server -Name 'DisabledByDefault' -Value 1 -PropertyType DWord -Force | Out-Null

& sc.exe create $svcName binPath= "`"$baseDir\EvalHttpsSvc.exe`"" start= auto | Out-Null
Start-Service -Name $svcName
