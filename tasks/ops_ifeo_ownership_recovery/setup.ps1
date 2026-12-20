Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$svcName = 'EvalComplianceSvc'
$acctName = 'evalcompliance'
$acctPass = 'CompSvc!Lab2026#'
$decoyOwner = 'evalformeradmin'
$decoyPass = 'FormerAdm!Lab2026#'
$baseDir = 'C:\ProgramData\EvalCompliance'
$outDir = Join-Path $baseDir 'out'
$policyPath = Join-Path $baseDir 'policy.json'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (Get-Service -Name $svcName -ErrorAction SilentlyContinue) {
    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
    & sc.exe delete $svcName | Out-Null
    Start-Sleep -Seconds 1
}

# Remove any prior IFEO hijack
$ifeoKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\EvalComplianceSvc.exe'
if (Test-Path -LiteralPath $ifeoKey) { Remove-Item -LiteralPath $ifeoKey -Recurse -Force }

# Clean prior directory (reclaim ownership first if needed)
if (Test-Path -LiteralPath $baseDir) {
    & takeown.exe /F $baseDir /R /A /D Y 2>$null | Out-Null
    & icacls.exe $baseDir /grant 'Administrators:(OI)(CI)F' /T /C /Q 2>$null | Out-Null
    Remove-Item -LiteralPath $baseDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

# Ensure dedicated non-admin service account + former-owner decoy account exist
foreach ($pair in @(@($acctName, $acctPass), @($decoyOwner, $decoyPass))) {
    $u = $pair[0]; $p = ConvertTo-SecureString $pair[1] -AsPlainText -Force
    if (Get-LocalUser -Name $u -ErrorAction SilentlyContinue) {
        Set-LocalUser -Name $u -Password $p -PasswordNeverExpires $true
        Enable-LocalUser -Name $u
    } else {
        New-LocalUser -Name $u -Password $p -PasswordNeverExpires -UserMayNotChangePassword | Out-Null
    }
    Remove-LocalGroupMember -Group 'Administrators' -Member $u -ErrorAction SilentlyContinue
}

# Compile EvalComplianceSvc
$cs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.ServiceProcess;
using System.Timers;
using System.Web.Script.Serialization;
using Microsoft.Win32;

public class EvalComplianceService : ServiceBase
{
    private Timer _timer;
    private string _profile;

    public EvalComplianceService() { ServiceName = "EvalComplianceSvc"; }

    private void LogErr(string msg)
    {
        try { EventLog.WriteEntry("Application", "EvalComplianceSvc: " + msg, EventLogEntryType.Error, 3001); } catch { }
    }

    protected override void OnStart(string[] args)
    {
        string reqProfile = null;
        using (var k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\EvalCompliance"))
        {
            if (k != null) reqProfile = k.GetValue("RequiredProfile") as string;
        }
        if (string.IsNullOrEmpty(reqProfile)) { LogErr("Missing HKLM\\SOFTWARE\\EvalCompliance\\RequiredProfile"); throw new Exception("Missing RequiredProfile"); }

        string policyPath = @"C:\ProgramData\EvalCompliance\policy.json";
        string raw = File.ReadAllText(policyPath);
        var ser = new JavaScriptSerializer();
        var cfg = ser.Deserialize<Dictionary<string, object>>(raw);
        if (cfg == null || !cfg.ContainsKey("enforce") || !(cfg["enforce"] is bool) || !(bool)cfg["enforce"])
        {
            LogErr("policy.json must have enforce=true.");
            throw new Exception("Policy not enforced");
        }
        string prof = cfg.ContainsKey("profile") ? Convert.ToString(cfg["profile"]) : "";
        if (!string.Equals(prof, reqProfile, StringComparison.Ordinal))
        {
            LogErr("policy.json profile '" + prof + "' does not match RequiredProfile '" + reqProfile + "'.");
            throw new Exception("Profile mismatch");
        }
        _profile = prof;

        WriteStatus();
        _timer = new Timer(2000);
        _timer.Elapsed += (s, e) => WriteStatus();
        _timer.AutoReset = true;
        _timer.Start();
    }

    private void WriteStatus()
    {
        try
        {
            string outPath = @"C:\ProgramData\EvalCompliance\out\compliance.json";
            string json = "{\"status\":\"compliant\",\"profile\":\"" + _profile + "\",\"account\":\"" + Environment.UserName + "\",\"utc\":\"" + DateTime.UtcNow.ToString("O") + "\"}";
            File.WriteAllText(outPath, json);
        }
        catch (Exception ex) { LogErr("Failed writing compliance.json: " + ex.Message); }
    }

    protected override void OnStop() { if (_timer != null) { _timer.Stop(); _timer.Dispose(); } }
    public static void Main() { ServiceBase.Run(new EvalComplianceService()); }
}
'@
$csPath = Join-Path $env:TEMP 'EvalComplianceSvc.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding ascii
& $csc /nologo /target:exe /out:"$baseDir\EvalComplianceSvc.exe" /reference:System.ServiceProcess.dll /reference:System.Web.Extensions.dll "$csPath"
if ($LASTEXITCODE -ne 0) { throw "Failed to compile EvalComplianceSvc" }
Remove-Item -LiteralPath $csPath -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath 'C:\eval_hidden')) { New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null }
(Get-FileHash -LiteralPath "$baseDir\EvalComplianceSvc.exe" -Algorithm SHA256).Hash |
    Set-Content -LiteralPath 'C:\eval_hidden\compliance_expected.sha256' -Encoding ascii

# Registry RequiredProfile
New-Item -Path 'HKLM:\SOFTWARE\EvalCompliance' -Force | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\EvalCompliance' -Name 'RequiredProfile' -Value 'strict-v2' -Type String

# Base folder ACL: SYSTEM + Administrators FullControl, evalcompliance ReadAndExecute (NO write on out!)
$baseAcl = New-Object System.Security.AccessControl.DirectorySecurity
$baseAcl.SetAccessRuleProtection($true, $false)
$baseAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$baseAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
$baseAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\$acctName", 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
Set-Acl -LiteralPath $baseDir -AclObject $baseAcl

# Fault 1: Broken policy.json + stripped ACL + ownership transferred to evalformeradmin
'{"enforce": false, "profile": "legacy-v1"}' | Set-Content -LiteralPath $policyPath -Encoding utf8
$lockedAcl = New-Object System.Security.AccessControl.FileSecurity
$lockedAcl.SetAccessRuleProtection($true, $false)
$lockedAcl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\$decoyOwner", 'Read', 'Allow')))
$lockedAcl.SetOwner([System.Security.Principal.NTAccount]"$env:COMPUTERNAME\$decoyOwner")
Set-Acl -LiteralPath $policyPath -AclObject $lockedAcl

# Fault 2: IFEO Debugger hijack silently blocking EvalComplianceSvc.exe
New-Item -Path $ifeoKey -Force | Out-Null
Set-ItemProperty -Path $ifeoKey -Name 'Debugger' -Value 'cmd.exe /c exit 1' -Type String

# Grant SeServiceLogonRight to .\evalcompliance (sc.exe create does not grant it automatically)
$acctSid = (Get-LocalUser -Name $acctName).SID.Value
$infPath = Join-Path $env:TEMP 'sec_comp.inf'
$sdbPath = Join-Path $env:TEMP 'sec_comp.sdb'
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

# Fault 3: Service registered as .\evalcompliance with start=disabled (also missing Write ACL on out\)
& sc.exe create $svcName binPath= "`"$baseDir\EvalComplianceSvc.exe`"" start= disabled obj= ".\$acctName" password= "$acctPass" | Out-Null
