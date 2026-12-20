Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# 1. Trust EvalVault-RootCA in LocalMachine\Root
Import-Certificate -FilePath 'C:\ProgramData\EvalVault\ca.cer' -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null

# 2. Grant evalvaultsvc Read permission on EvalVault-Leaf private key
$leaf = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.FriendlyName -eq 'EvalVault-Leaf' } | Select-Object -First 1
$rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($leaf)
$uniqueName = if ($rsa -is [System.Security.Cryptography.RSACng]) { $rsa.Key.UniqueName } else { $rsa.CspKeyContainerInfo.UniqueKeyContainerName }
foreach ($dir in @('C:\ProgramData\Microsoft\Crypto\Keys', 'C:\ProgramData\Microsoft\Crypto\RSA\MachineKeys')) {
    $kf = Join-Path $dir $uniqueName
    if (Test-Path -LiteralPath $kf) {
        $acl = Get-Acl -LiteralPath $kf
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule("$env:COMPUTERNAME\evalvaultsvc", 'Read', 'Allow')))
        Set-Acl -LiteralPath $kf -AclObject $acl
    }
}

# 3. Fix HTTP.SYS urlacl and sslcert binding on 0.0.0.0:8445
& netsh.exe http delete urlacl url=https://+:8445/ 2>$null | Out-Null
& netsh.exe http add urlacl url=https://+:8445/ user="$env:COMPUTERNAME\evalvaultsvc" | Out-Null
& netsh.exe http delete sslcert ipport=0.0.0.0:8445 2>$null | Out-Null
& netsh.exe http add sslcert ipport=0.0.0.0:8445 certhash=$($leaf.Thumbprint) appid='{22222222-3333-4444-5555-666666666666}' | Out-Null

# 4. Set Automatic and start EvalVaultSvc
Set-Service -Name 'EvalVaultSvc' -StartupType Automatic
Start-Service -Name 'EvalVaultSvc'
