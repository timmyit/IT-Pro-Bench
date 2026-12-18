<#
.SYNOPSIS
    Guest provisioning script run inside the build VM before sealing the golden VHDX.
    Installs PowerShell 7.4 LTS, registers the PowerShell.7 VMBus endpoint, installs pinned
    Pester 5 & PSScriptAnalyzer, disables background OS noise, creates C:\work & C:\eval_hidden,
    and clears Event Logs.
#>
[CmdletBinding()]
param(
    [string]$PwshVersion = '7.4.6',
    [string]$PesterVersion = '5.6.1',
    [string]$PssaVersion = '1.23.0'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Write-Output "[Provision] Installing PowerShell $PwshVersion..."
$pwshExe = 'C:\Program Files\PowerShell\7\pwsh.exe'
if (-not (Test-Path $pwshExe)) {
    $msiUrl = "https://github.com/PowerShell/PowerShell/releases/download/v$PwshVersion/PowerShell-$PwshVersion-win-x64.msi"
    $msiPath = Join-Path $env:TEMP "PowerShell-$PwshVersion-win-x64.msi"
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        $dl = Start-Process -FilePath 'curl.exe' -ArgumentList @(
            '-fsSL', '--retry', '4', '--retry-delay', '3',
            '-o', "`"$msiPath`"", "`"$msiUrl`""
        ) -Wait -PassThru -NoNewWindow
        if ($dl.ExitCode -ne 0) {
            throw "Failed to download PowerShell $PwshVersion MSI via curl.exe (exit code $($dl.ExitCode))."
        }
    } else {
        Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing
    }
    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @(
        '/i', "`"$msiPath`"",
        '/qn', '/norestart',
        'ADD_EXPLORER_CONTEXT_MENU_OPENPOWERSHELL=0',
        'ADD_FILE_CONTEXT_MENU_RUNPOWERSHELL=0',
        'ENABLE_PSREMOTING=1',
        'REGISTER_MANIFEST=1'
    ) -Wait -PassThru
    if ($proc.ExitCode -notin @(0, 3010)) {
        throw "PowerShell 7 MSI install failed with exit code $($proc.ExitCode)"
    }
    Remove-Item -LiteralPath $msiPath -Force -ErrorAction SilentlyContinue
}

if (-not (Test-Path $pwshExe)) {
    throw "pwsh.exe not found at $pwshExe after MSI install."
}

Write-Output "[Provision] Registering PowerShell.7 remoting endpoint and installing Pester $PesterVersion + PSScriptAnalyzer $PssaVersion..."
try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force } catch [System.Security.SecurityException] { }
$pwshSetup = @"
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
try { Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force } catch [System.Security.SecurityException] { }
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
    Install-PSResource -Name Pester -Version '$PesterVersion' -Scope AllUsers -TrustRepository -Reinstall -AcceptLicense
    Install-PSResource -Name PSScriptAnalyzer -Version '$PssaVersion' -Scope AllUsers -TrustRepository -Reinstall -AcceptLicense
} else {
    Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force | Out-Null
    Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
    Install-Module -Name Pester -RequiredVersion '$PesterVersion' -Scope AllUsers -Force -SkipPublisherCheck -AllowClobber
    Install-Module -Name PSScriptAnalyzer -RequiredVersion '$PssaVersion' -Scope AllUsers -Force -SkipPublisherCheck -AllowClobber
}
"@
& $pwshExe -NoProfile -NonInteractive -Command $pwshSetup
if ($LASTEXITCODE -ne 0) {
    throw "pwsh module/remoting setup failed with exit code $LASTEXITCODE"
}

Write-Output "[Provision] Configuring Hyper-V integration services and disabling background OS noise..."
foreach ($svc in @('vmicguestinterface', 'vmictimesync')) {
    if (Get-Service -Name $svc -ErrorAction SilentlyContinue) {
        Set-Service -Name $svc -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service -Name $svc -ErrorAction SilentlyContinue
    }
}

foreach ($noisy in @('wuauserv', 'UsoSvc', 'SysMain', 'DiagTrack')) {
    if (Get-Service -Name $noisy -ErrorAction SilentlyContinue) {
        Stop-Service -Name $noisy -Force -ErrorAction SilentlyContinue
        Set-Service -Name $noisy -StartupType Disabled -ErrorAction SilentlyContinue
    }
}

try {
    Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction SilentlyContinue
    Set-MpPreference -DisableScheduleScan $true -ErrorAction SilentlyContinue
} catch { }

Write-Output "[Provision] Creating C:\work and C:\eval_hidden..."
New-Item -ItemType Directory -Force -Path 'C:\work' | Out-Null
New-Item -ItemType Directory -Force -Path 'C:\eval_hidden' | Out-Null

# Restrict C:\eval_hidden to SYSTEM + Administrators
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
foreach ($id in @('NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')) {
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $id, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'
    )
    $acl.AddAccessRule($rule)
}
Set-Acl -LiteralPath 'C:\eval_hidden' -AclObject $acl

Write-Output "[Provision] Clearing Event Logs and temp files..."
foreach ($log in @('Application', 'System')) {
    & wevtutil.exe cl $log 2>$null | Out-Null
}
Get-ChildItem -Path $env:TEMP -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

Write-Output "[Provision] Complete."
