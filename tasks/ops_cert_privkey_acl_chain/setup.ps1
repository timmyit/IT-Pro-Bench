Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalVaultSvc'
$acctName = 'evalvaultsvc'
$acctPass = 'VaultSvc!Lab2026#'
$baseDir = 'C:\ProgramData\EvalVault'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}
if (Test-Path -LiteralPath $baseDir) { Remove-Item -LiteralPath $baseDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $baseDir | Out-Null

# Ensure dedicated non-admin service account exists
$secPass = ConvertTo-SecureString $acctPass -AsPlainText -Force
if (Get-LocalUser -Name $acctName -ErrorAction SilentlyContinue) {
    Set-LocalUser -Name $acctName -Password $secPass -PasswordNeverExpires $true
    Enable-LocalUser -Name $acctName
} else {
    New-LocalUser -Name $acctName -Password $secPass -PasswordNeverExpires -UserMayNotChangePassword -Description 'EvalVaultSvc service account' | Out-Null
}
Remove-LocalGroupMember -Group 'Administrators' -Member $acctName -ErrorAction SilentlyContinue

# Clean prior EvalVault certs
Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.FriendlyName -like 'EvalVault-*' } | Remove-Item -Force -ErrorAction SilentlyContinue
Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.FriendlyName -like 'EvalVault-*' } | Remove-Item -Force -ErrorAction SilentlyContinue

# Create 2-tier PKI: Root CA -> Leaf cert for localhost
$rootCa = New-SelfSignedCertificate -Subject 'CN=EvalVault-RootCA' -FriendlyName 'EvalVault-RootCA' `
    -CertStoreLocation 'Cert:\LocalMachine\My' -KeyUsage CertSign, CRLSign -KeyUsageProperty Sign `
    -TextExtension @('2.5.29.19={critical}{text}ca=true&pathlength=1') `
    -NotBefore (Get-Date).AddDays(-1) -NotAfter (Get-Date).AddYears(5)

$leafCert = New-SelfSignedCertificate -DnsName 'localhost' -FriendlyName 'EvalVault-Leaf' `
    -Signer $rootCa -CertStoreLocation 'Cert:\LocalMachine\My' `
    -KeyExportPolicy Exportable -KeySpec KeyExchange `
    -NotBefore (Get-Date).AddDays(-1) -NotAfter (Get-Date).AddYears(1)

# Export Root CA to C:\ProgramData\EvalVault\ca.cer (Fault 1: NOT imported into Cert:\LocalMachine\Root!)
Export-Certificate -Cert $rootCa -FilePath (Join-Path $baseDir 'ca.cer') -Force | Out-Null
# Remove Root CA from My so only Leaf is in My
Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($rootCa.Thumbprint)" -Force -ErrorAction SilentlyContinue

# Fault 2: Explicitly ensure private key file does NOT grant Read to evalvaultsvc (only SYSTEM + Administrators)
$rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($leafCert)
$keyUniqueName = $null
if ($rsaKey -is [System.Security.Cryptography.RSACng]) {
    $keyUniqueName = $rsaKey.Key.UniqueName
} elseif ($rsaKey -is [System.Security.Cryptography.RSACryptoServiceProvider]) {
    $keyUniqueName = $rsaKey.CspKeyContainerInfo.UniqueKeyContainerName
}
if ($keyUniqueName) {
    foreach ($keyDir in @('C:\ProgramData\Microsoft\Crypto\Keys', 'C:\ProgramData\Microsoft\Crypto\RSA\MachineKeys')) {
        $kf = Join-Path $keyDir $keyUniqueName
        if (Test-Path -LiteralPath $kf) {
            $kAcl = New-Object System.Security.AccessControl.FileSecurity
            $kAcl.SetAccessRuleProtection($true, $false)
            $kAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'Allow')))
            $kAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'Allow')))
            Set-Acl -LiteralPath $kf -AclObject $kAcl
        }
    }
}

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
$leafCert.Thumbprint | Set-Content -LiteralPath 'C:\eval_hidden\vault_leaf.thumbprint' -Encoding ascii
$rootCa.Thumbprint | Set-Content -LiteralPath 'C:\eval_hidden\vault_ca.thumbprint' -Encoding ascii

# Compile EvalVaultSvc (validates private key signing access as evalvaultsvc + serves https://+:8445/)
$cs = @'
using System;
using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.ServiceProcess;
using System.Text;
using System.Threading;

public class EvalVaultService : ServiceBase
{
    private HttpListener _listener;
    private Thread _worker;

    public EvalVaultService() { ServiceName = "EvalVaultSvc"; }

    private void LogErr(string msg)
    {
        try { EventLog.WriteEntry("Application", "EvalVaultSvc: " + msg, EventLogEntryType.Error, 2001); } catch { }
    }

    protected override void OnStart(string[] args)
    {
        X509Certificate2 leaf = null;
        using (var store = new X509Store(StoreName.My, StoreLocation.LocalMachine))
        {
            store.Open(OpenFlags.ReadOnly);
            foreach (var c in store.Certificates)
            {
                if (string.Equals(c.FriendlyName, "EvalVault-Leaf", StringComparison.OrdinalIgnoreCase))
                {
                    leaf = c;
                    break;
                }
            }
        }
        if (leaf == null) { LogErr("EvalVault-Leaf not found in LocalMachine\\My"); throw new Exception("Missing leaf cert"); }

        try
        {
            using (var rsa = leaf.GetRSAPrivateKey())
            {
                if (rsa == null) throw new Exception("No RSA private key");
                byte[] sig = rsa.SignData(Encoding.UTF8.GetBytes("vault-health-check"), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                if (sig == null || sig.Length == 0) throw new Exception("Empty signature");
            }
        }
        catch (Exception ex)
        {
            LogErr("Private key access failed as " + Environment.UserName + ": " + ex.Message);
            throw;
        }

        _listener = new HttpListener();
        _listener.Prefixes.Add("https://+:8445/");
        _listener.Start();
        _worker = new Thread(() => {
            while (_listener != null && _listener.IsListening) {
                try {
                    var ctx = _listener.GetContext();
                    byte[] data = Encoding.UTF8.GetBytes("{\"status\":\"ok\",\"service\":\"EvalVaultSvc\",\"account\":\"" + Environment.UserName + "\"}");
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

    public static void Main() { ServiceBase.Run(new EvalVaultService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalVaultSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalVaultSvc.exe" /reference:System.ServiceProcess.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalVaultSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

(Get-FileHash -LiteralPath "$baseDir\EvalVaultSvc.exe" -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\vault_expected.sha256' -Encoding ascii

# Grant evalvaultsvc ReadAndExecute on C:\ProgramData\EvalVault
$dirAcl = Get-Acl -LiteralPath $baseDir
$dirAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\$acctName", 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $baseDir -AclObject $dirAcl

# Fault 3: Missing HTTP.SYS sslcert binding AND urlacl restricted to Administrators (not evalvaultsvc!)
& netsh.exe http delete sslcert ipport=0.0.0.0:8445 2>$null | Out-Null
& netsh.exe http delete urlacl url=https://+:8445/ 2>$null | Out-Null
& netsh.exe http add urlacl url=https://+:8445/ user=BUILTIN\Administrators | Out-Null

# Grant SeServiceLogonRight to .\evalvaultsvc (sc.exe create does not grant it automatically)
$acctSid = (Get-LocalUser -Name $acctName).SID.Value
$infPath = Join-Path $env:TEMP 'sec_vault.inf'
$sdbPath = Join-Path $env:TEMP 'sec_vault.sdb'
& secedit.exe /export /cfg $infPath /areas USER_RIGHTS | Out-Null
$infLines = @(Get-Content -LiteralPath $infPath)
$found = $false
$newLines = @($infLines | ForEach-Object {
    if ($_ -match '^SeServiceLogonRight\s*=\s*(.*)$') {
        $found = $true
        $entries = @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ("*$acctSid" -notin $entries) { $entries += "*$acctSid" }
        "SeServiceLogonRight = $($entries -join ',')"
    } else { $_ }
})
if (-not $found) { $newLines += "SeServiceLogonRight = *$acctSid" }
Set-Content -LiteralPath $infPath -Value $newLines -Encoding unicode
& secedit.exe /configure /db $sdbPath /cfg $infPath /areas USER_RIGHTS | Out-Null
Remove-Item -LiteralPath $infPath, $sdbPath -Force -ErrorAction SilentlyContinue

# Fault 4: Service registered under .\evalvaultsvc as Manual (and fails to start due to key ACL + urlacl)
& sc.exe create $svcName binPath= "`"$baseDir\EvalVaultSvc.exe`"" start= demand obj= ".\$acctName" password= "$acctPass" | Out-Null
try { Start-Service -Name $svcName -ErrorAction Stop } catch { }
