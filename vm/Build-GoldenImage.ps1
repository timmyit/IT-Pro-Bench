#Requires -Version 7.0
<#
.SYNOPSIS
    Build golden Windows VHDX images for IT Pro Bench.
.DESCRIPTION
    Applies a Windows Eval ISO offline via DISM onto a GPT/UEFI VHDX, injects a tokenized unattend.xml,
    first-boots through OOBE with a temporary NAT switch, settles CBS/provisioning completely, runs
    vm\Provision-Guest.ps1 (PowerShell 7.4 LTS, PowerShell.7 VMBus endpoint, Pester 5, PSScriptAnalyzer,
    noise suppression), shuts down cleanly, and seals the VHDX as a read-only differencing parent with
    a <Name>.json sidecar manifest.

    Optionally initializes the air-gapped Standard Checkpoint VM (ITOpsEval-Win / GoldenClean) when
    -InitializeCheckpointVm is passed.
#>
[CmdletBinding()]
param(
    [string]$IsoPath,
    [string]$IsoFolder,
    [string]$Name,
    [string]$EditionPattern,
    [int]$Index,
    [int]$SizeGB = 60,
    [string]$PwshVersion = '7.4.6',
    [switch]$ListEditions,
    [switch]$Rebuild,
    [switch]$InitializeCheckpointVm
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\..\src\Common.ps1"

$repoRoot = Split-Path -Parent $PSScriptRoot
$settings = Get-EvalSettings

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw "Build-GoldenImage.ps1 must run elevated (required for Mount-VHD, dism, bcdboot)." }

$cred = Get-EvalGuestCredential -Settings $settings

function Get-WindowsImageIdentity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ImageFile,
        [Parameter(Mandatory)][string]$IsoName,
        [string]$EditionPattern,
        [int]$Index,
        $EditionRules
    )
    $clientRules = @('Enterprise$', 'Pro$')
    $serverRules = @('Standard.*Desktop Experience', 'Datacenter.*Desktop Experience')
    if ($EditionRules) {
        if ($EditionRules.PSObject.Properties['client'] -and $EditionRules.client) { $clientRules = @($EditionRules.client) }
        if ($EditionRules.PSObject.Properties['server'] -and $EditionRules.server) { $serverRules = @($EditionRules.server) }
    }
    $clientReleaseTable = @{
        '22000' = '21H2'; '22621' = '22H2'; '22631' = '23H2'; '26100' = '24H2'; '26200' = '25H2'
        '19044' = '21H2'; '19045' = '22H2'
    }

    $wimInfo = & dism.exe /English /Get-WimInfo /WimFile:"$ImageFile"
    if ($LASTEXITCODE -ne 0) {
        throw "dism /Get-WimInfo failed ($LASTEXITCODE): $(($wimInfo | Select-Object -Last 4) -join ' ')"
    }
    $editions = [System.Collections.Generic.List[object]]::new()
    $cur = @{}
    foreach ($line in @($wimInfo)) {
        if ($line -match '^\s*Index\s*:\s*(\d+)') {
            if ($cur.Count) { $editions.Add([PSCustomObject]$cur); $cur = @{} }
            $cur.Index = [int]$Matches[1]
        } elseif ($line -match '^\s*Name\s*:\s*(.+)$') {
            $cur['Name'] = $Matches[1].Trim()
        }
    }
    if ($cur.Count) { $editions.Add([PSCustomObject]$cur) }
    $parseable = @($editions | Where-Object { $_.PSObject.Properties['Index'] -and $_.PSObject.Properties['Name'] })
    if ($parseable.Count -eq 0) {
        throw "Could not parse editions from dism output. Run with -ListEditions -IsoPath `"$IsoName`"."
    }
    $names = @($parseable.Name)

    $osFamily = ($names -match 'Windows Server') ? 'server' : 'client'
    if ($osFamily -eq 'server') {
        $year = ($names | ForEach-Object { if ($_ -match 'Windows Server\s+(\d{4})') { $Matches[1] } } | Select-Object -First 1)
        if (-not $year) { throw "Could not determine Windows Server year from editions: $($names -join ' | '). Pass -Name." }
        $targetName = "WinServer$year"
    } else {
        $osVer = ($names | ForEach-Object { if ($_ -match 'Windows\s+(\d+)') { $Matches[1] } } | Select-Object -First 1)
        if (-not $osVer) { throw "Could not determine client Windows version from editions: $($names -join ' | '). Pass -Name." }
    }

    if ($Index) {
        $editionIndex = $Index
        $editionName = ($parseable | Where-Object Index -eq $Index | Select-Object -First 1).Name
        if (-not $editionName) { $editionName = "(index $Index)" }
    } elseif ($EditionPattern) {
        $pick = $parseable | Where-Object { $_.Name -match $EditionPattern } | Select-Object -First 1
        if (-not $pick) {
            throw "No edition matched -EditionPattern '$EditionPattern'. Available: $(($parseable | ForEach-Object { "$($_.Index)=$($_.Name)" }) -join ' | ')"
        }
        $editionIndex = $pick.Index; $editionName = $pick.Name
    } else {
        $rules = ($osFamily -eq 'server') ? $serverRules : $clientRules
        $pick = $null
        foreach ($rule in $rules) {
            $pick = $parseable | Where-Object { $_.Name -match $rule } | Select-Object -First 1
            if ($pick) { break }
        }
        if (-not $pick) {
            $pick = $parseable[0]
            Write-EvalLog "No edition matched default $osFamily rules — falling back to index $($pick.Index)=$($pick.Name)." -Level WARN
        }
        $editionIndex = $pick.Index; $editionName = $pick.Name
    }

    $detail = & dism.exe /English /Get-WimInfo /WimFile:"$ImageFile" /Index:$editionIndex
    $language = $null; $inLang = $false
    foreach ($l in @($detail)) {
        if ($l -match '^\s*Languages\s*:?\s*$') { $inLang = $true; continue }
        if ($inLang) {
            if ($l -match '^\s*([A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)\s*(\(Default\))?\s*$') {
                if (-not $language -or $Matches.ContainsKey(2)) { $language = $Matches[1] }
                if ($Matches.ContainsKey(2)) { break }
            } elseif ($l -notmatch '^\s*$') { break }
        }
    }
    if (-not $language -and $IsoName -match '^([A-Za-z]{2}(?:-[A-Za-z]{2,4})?)_') { $language = $Matches[1] }
    if ($language) {
        $parts = $language -split '-'
        $language = ($parts[0].ToLower() + '-' + (($parts[1..($parts.Count - 1)] |
            ForEach-Object { $_.Length -eq 2 ? $_.ToUpper() : $_ }) -join '-'))
    }
    $defaultLang = ($settings.vm.PSObject.Properties['goldenDefaultLanguage'] -and $settings.vm.goldenDefaultLanguage) `
        ? $settings.vm.goldenDefaultLanguage : 'en-US'

    $build = $null; $ubr = $null; $afterIndex = $false
    foreach ($l in @($detail)) {
        if ($l -match '^\s*Index\s*:\s*\d+') { $afterIndex = $true; continue }
        if ($afterIndex -and -not $build -and $l -match '^\s*Version\s*:\s*\d+\.\d+\.(\d+)') { $build = $Matches[1]; continue }
        if ($afterIndex -and $l -match '^\s*ServicePack Build\s*:\s*(\d+)') { $ubr = $Matches[1]; break }
    }
    $fullBuild = if ($build) { ($ubr -and $ubr -ne '0') ? "$build.$ubr" : $build } else { $null }

    $release = ($osFamily -eq 'server') ? $year : $null
    if ($osFamily -eq 'client') {
        $tableRelease = ($build -and $clientReleaseTable.ContainsKey($build)) ? $clientReleaseTable[$build] : $null
        $fileRelease = ($IsoName -match 'version[_-]?(\d{2}[hH]\d)') ? $Matches[1].ToUpper() : $null
        $release = $fileRelease ?? $tableRelease
        if (-not $release) {
            throw "Could not determine client release for build '$build' / ISO '$IsoName'. Pass -Name."
        }
        $targetName = "Win$osVer-$release"
    }

    if ($language -and $language -ne $defaultLang) { $targetName = "$targetName-$language" }
    if ($fullBuild) { $targetName = "$targetName-$fullBuild" }

    return [PSCustomObject]@{
        Name         = $targetName
        EditionIndex = $editionIndex
        EditionName  = $editionName
        OsFamily     = $osFamily
        Release      = $release
        Language     = ($language ?? $defaultLang)
        Build        = ($fullBuild ?? '')
    }
}

function Build-OneGoldenImage {
    param(
        [Parameter(Mandatory)][string]$Iso,
        [string]$NameOverride,
        [string]$EditionPattern,
        [int]$IndexOverride,
        [int]$Size = 60
    )

    if (-not (Test-Path -LiteralPath $Iso)) { throw "ISO not found: $Iso" }
    $Iso = (Resolve-Path -LiteralPath $Iso).ProviderPath
    $goldenDir = $settings.vm.goldenDir
    $isoLeaf = Split-Path -Leaf $Iso

    Write-EvalLog "Mounting ISO $isoLeaf" -Level STEP
    $mount = Mount-DiskImage -ImagePath $Iso -PassThru -ErrorAction Stop
    try {
        $isoDrive = ($mount | Get-Volume).DriveLetter + ':'
        $wim = Join-Path $isoDrive 'sources\install.wim'
        $esd = Join-Path $isoDrive 'sources\install.esd'
        $imageFile = if (Test-Path $wim) { $wim } elseif (Test-Path $esd) { $esd } else { throw "No install.wim/.esd on ISO." }

        $id = Get-WindowsImageIdentity -ImageFile $imageFile -IsoName $isoLeaf -EditionPattern $EditionPattern `
            -Index $IndexOverride -EditionRules ($settings.vm.PSObject.Properties['edition'] ? $settings.vm.edition : $null)
        $targetName = $NameOverride ? $NameOverride : $id.Name
        $editionIndex = $id.EditionIndex
        Write-EvalLog "[$targetName] Detected $($id.OsFamily) '$($id.EditionName)' (index $editionIndex), lang $($id.Language), build $($id.Build)" -Level OK

        $vhdxPath = Join-Path $goldenDir "$targetName.vhdx"
        $manifestPath = Join-Path $goldenDir "$targetName.json"
        if (Test-Path -LiteralPath $vhdxPath) {
            if (-not $Rebuild -and (Test-Path -LiteralPath $manifestPath)) {
                Write-EvalLog "[$targetName] Golden VHDX already exists — skipping. (Use -Rebuild to replace.)" -Level OK
                return $vhdxPath
            }
            if (-not $Rebuild) {
                Write-EvalLog "[$targetName] Found incomplete/unsealed VHDX (missing $targetName.json) — cleaning up and rebuilding." -Level WARN
            }
            $staleBuildVm = "$($settings.vm.vmNamePrefix)-GoldenBuild-$targetName"
            if (Get-VM -Name $staleBuildVm -ErrorAction SilentlyContinue) {
                Write-EvalLog "[$targetName] Removing leftover build VM '$staleBuildVm'." -Level WARN
                Stop-VM -Name $staleBuildVm -TurnOff -Force -ErrorAction SilentlyContinue
                Remove-VM -Name $staleBuildVm -Force
            }
            $referencing = Get-VM -ErrorAction SilentlyContinue | Get-VMHardDiskDrive -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -and ((Get-VHD -Path $_.Path -ErrorAction SilentlyContinue).ParentPath -eq $vhdxPath) }
            if ($referencing) {
                throw "[$targetName] Cannot rebuild: VM(s) still reference $vhdxPath ($(($referencing.VMName | Select-Object -Unique) -join ', ')). Run .\vm\Remove-EvalVms.ps1 first."
            }
            Write-EvalLog "[$targetName] Removing existing golden VHDX." -Level WARN
            Set-ItemProperty -LiteralPath $vhdxPath -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $vhdxPath -Force
        }
        if (-not (Test-Path -LiteralPath $goldenDir)) { New-Item -ItemType Directory -Force -Path $goldenDir | Out-Null }

        # 1. Render tokenized unattend.xml
        $unattendTemplate = Join-Path $repoRoot 'vm\unattend.template.xml'
        $pwPlain = $cred.GetNetworkCredential().Password
        $compName = if ($settings.vm.PSObject.Properties['computerName'] -and $settings.vm.computerName) { $settings.vm.computerName } else { 'ITOPSEVAL-WIN' }
        $unattendXml = (Get-Content -LiteralPath $unattendTemplate -Raw).
            Replace('{{USERNAME}}', $settings.vm.guestUsername).
            Replace('{{PASSWORD}}', [System.Security.SecurityElement]::Escape($pwPlain)).
            Replace('{{LANGUAGE}}', $id.Language).
            Replace('{{COMPUTERNAME}}', $compName)
        $unattendOut = Join-Path $goldenDir "unattend-$targetName.xml"
        Set-Content -LiteralPath $unattendOut -Value $unattendXml -Encoding utf8

        # 2. Create + partition GPT/UEFI VHDX
        Write-EvalLog "[$targetName] Creating $Size GB dynamic VHDX..." -Level STEP
        New-VHD -Path $vhdxPath -SizeBytes ($Size * 1GB) -Dynamic | Out-Null
        $disk = Mount-VHD -Path $vhdxPath -Passthru | Get-Disk
        Initialize-Disk -Number $disk.Number -PartitionStyle GPT
        $efi = New-Partition -DiskNumber $disk.Number -Size 100MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
        Format-Volume -Partition $efi -FileSystem FAT32 -Confirm:$false | Out-Null
        $efi | Set-Partition -NewDriveLetter S
        New-Partition -DiskNumber $disk.Number -Size 16MB -GptType '{e3c9e316-0b5c-4db8-817d-f92df00215ae}' | Out-Null
        $win = New-Partition -DiskNumber $disk.Number -UseMaximumSize -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'
        Format-Volume -Partition $win -FileSystem NTFS -Confirm:$false | Out-Null
        $win | Set-Partition -NewDriveLetter W

        # 3. Apply Windows image + UEFI boot files + unattend.xml
        Write-EvalLog "[$targetName] Applying Windows image via DISM..." -Level STEP
        $applyOut = & dism.exe /English /Apply-Image /ImageFile:"$imageFile" /Index:$editionIndex /ApplyDir:W:\
        if ($LASTEXITCODE -ne 0) {
            throw "dism /Apply-Image failed ($LASTEXITCODE): $(($applyOut | Select-Object -Last 4) -join ' ')"
        }
        & bcdboot W:\Windows /s S: /f UEFI | Out-Null

        $panther = 'W:\Windows\Panther'
        if (-not (Test-Path $panther)) { New-Item -ItemType Directory -Force -Path $panther | Out-Null }
        Copy-Item -LiteralPath $unattendOut -Destination (Join-Path $panther 'unattend.xml') -Force
        Write-EvalLog "[$targetName] unattend.xml injected." -Level OK
    } finally {
        if (Test-Path 'W:\Windows') { Dismount-VHD -Path $vhdxPath -ErrorAction SilentlyContinue }
        Dismount-DiskImage -ImagePath $Iso -ErrorAction SilentlyContinue | Out-Null
    }

    # 4. First boot through OOBE with temporary NAT switch for guest provisioning
    $buildVm = "$($settings.vm.vmNamePrefix)-GoldenBuild-$targetName"
    Write-EvalLog "[$targetName] Creating build VM '$buildVm'..." -Level STEP
    if (Get-VM -Name $buildVm -ErrorAction SilentlyContinue) {
        Stop-VM -Name $buildVm -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $buildVm -Force
    }

    $buildSwitch = $settings.vm.buildSwitchName
    New-VM -Name $buildVm -Generation 2 -MemoryStartupBytes $settings.vm.memoryStartupBytes `
        -VHDPath $vhdxPath -SwitchName $buildSwitch | Out-Null
    Set-VMMemory -VMName $buildVm -DynamicMemoryEnabled $false
    Set-VM -Name $buildVm -ProcessorCount $settings.vm.cpuCount -AutomaticCheckpointsEnabled $false
    Enable-VMIntegrationService -VMName $buildVm -Name 'Guest Service Interface'
    Start-VM -Name $buildVm

    Write-EvalLog "[$targetName] Waiting for OOBE + PowerShell Direct..." -Level STEP
    $deadline = (Get-Date).AddSeconds($settings.vm.bootTimeoutSec * 2)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 15
        try {
            $r = Invoke-Command -VMName $buildVm -Credential $cred -ScriptBlock { $env:COMPUTERNAME } -ErrorAction Stop
            if ($r) { $ready = $true; break }
        } catch { Write-EvalLog "  [$targetName] ...still booting" }
    }
    if (-not $ready) { throw "[$targetName] VM did not become reachable via PowerShell Direct within timeout." }

    # 5. OOBE/CBS settle loop before guest provisioning
    $getState = {
        $s = Invoke-Command -VMName $buildVm -Credential $cred -ScriptBlock {
            $img = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State' -ErrorAction SilentlyContinue).ImageState
            $pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue)
            $pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
                       ($pfro -and $pfro.PendingFileRenameOperations)
            [PSCustomObject]@{ ImageState = $img; Pending = [bool]$pending }
        } -ErrorAction SilentlyContinue
        if ($s -and $s.PSObject.Properties['ImageState'] -and $s.PSObject.Properties['Pending']) { $s } else { $null }
    }

    for ($cycle = 1; $cycle -le 4; $cycle++) {
        $provDeadline = (Get-Date).AddSeconds($settings.vm.bootTimeoutSec * 2)
        $state = $null
        while ((Get-Date) -lt $provDeadline) {
            $state = & $getState
            if ($state -and $state.ImageState -eq 'IMAGE_STATE_COMPLETE') { break }
            Write-EvalLog "[$targetName]   waiting for provisioning (ImageState=$($state ? "$($state.ImageState)" : 'unreachable'))..."
            Start-Sleep -Seconds 15
        }
        if (-not ($state -and $state.ImageState -eq 'IMAGE_STATE_COMPLETE')) {
            throw "[$targetName] Provisioning did not complete — NOT sealing a half-provisioned golden image."
        }
        if (-not $state.Pending) {
            Write-EvalLog "[$targetName] OS settled (IMAGE_STATE_COMPLETE, no pending reboot)." -Level OK
            break
        }
        Write-EvalLog "[$targetName] Pending reboot detected — graceful in-guest restart (cycle $cycle/4)..." -Level STEP
        Invoke-Command -VMName $buildVm -Credential $cred -ScriptBlock { Restart-Computer -Force } -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 20
        $back = $false
        $rebootDeadline = (Get-Date).AddSeconds($settings.vm.bootTimeoutSec)
        while ((Get-Date) -lt $rebootDeadline) {
            try {
                if (Invoke-Command -VMName $buildVm -Credential $cred -ScriptBlock { 'up' } -ErrorAction Stop) { $back = $true; break }
            } catch { Start-Sleep -Seconds 15 }
        }
        if (-not $back) { throw "[$targetName] VM did not return after settle-reboot." }
    }

    # 6. Run IT Pro Bench guest provisioning (pwsh 7, PowerShell.7 endpoint, Pester 5, PSSA, noise suppression)
    Write-EvalLog "[$targetName] Provisioning guest (PowerShell $PwshVersion, Pester $($settings.vm.pesterVersion), PSSA $($settings.vm.pssaVersion))..." -Level STEP
    $provScript = Join-Path $repoRoot 'vm\Provision-Guest.ps1'
    $sess = New-PSSession -VMName $buildVm -Credential $cred
    try {
        Copy-Item -ToSession $sess -Path $provScript -Destination 'C:\Windows\Temp\Provision-Guest.ps1' -Force
        Invoke-Command -Session $sess -ScriptBlock {
            param($pwshV, $pesterV, $pssaV)
            Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
            & 'C:\Windows\Temp\Provision-Guest.ps1' -PwshVersion $pwshV -PesterVersion $pesterV -PssaVersion $pssaV
            Remove-Item 'C:\Windows\Temp\Provision-Guest.ps1' -Force -ErrorAction SilentlyContinue
        } -ArgumentList $PwshVersion, $settings.vm.pesterVersion, $settings.vm.pssaVersion | ForEach-Object {
            Write-EvalLog "  [$targetName] $_"
        }
    } finally {
        Remove-PSSession $sess -ErrorAction SilentlyContinue
    }

    # Verify PowerShell.7 VMBus endpoint works before sealing
    $ps7Major = Invoke-Command -VMName $buildVm -Credential $cred -ConfigurationName 'PowerShell.7' -ScriptBlock {
        $PSVersionTable.PSVersion.Major
    }
    if ($ps7Major -ne 7) { throw "[$targetName] PowerShell.7 endpoint verification failed (got major=$ps7Major)." }
    Write-EvalLog "[$targetName] PowerShell.7 VMBus endpoint verified." -Level OK

    # 7. Clean shutdown, detach, seal read-only VHDX + write manifest
    Write-EvalLog "[$targetName] Shutting down and sealing golden VHDX..." -Level STEP
    Stop-VM -Name $buildVm -Force
    do { Start-Sleep -Seconds 3 } while ((Get-VM -Name $buildVm).State -ne 'Off')
    Remove-VM -Name $buildVm -Force
    Set-ItemProperty -LiteralPath $vhdxPath -Name IsReadOnly -Value $true

    [ordered]@{
        name         = $targetName
        osFamily     = $id.OsFamily
        release      = $id.Release
        language     = $id.Language
        build        = $id.Build
        editionName  = $id.EditionName
        editionIndex = $id.EditionIndex
        isoFile      = $isoLeaf
        pwshVersion  = $PwshVersion
        pester       = $settings.vm.pesterVersion
        pssa         = $settings.vm.pssaVersion
        builtUtc     = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $goldenDir "$targetName.json") -Encoding utf8

    Write-EvalLog "[$targetName] Golden image ready (read-only): $vhdxPath" -Level OK
    return $vhdxPath
}

function Initialize-AirGappedCheckpointVm {
    param([Parameter(Mandatory)][string]$GoldenVhdx)

    $vmName = $settings.vm.checkpointVmName
    $snapName = $settings.vm.snapshotName
    $diskDir = $settings.vm.differencingDiskDir
    if (-not (Test-Path -LiteralPath $diskDir)) { New-Item -ItemType Directory -Force -Path $diskDir | Out-Null }
    $diffPath = Join-Path $diskDir "$vmName.vhdx"

    if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
        Write-EvalLog "Removing existing checkpoint VM '$vmName'..." -Level WARN
        Stop-VM -Name $vmName -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $vmName -Force
    }
    if (Test-Path -LiteralPath $diffPath) { Remove-Item -LiteralPath $diffPath -Force }

    Write-EvalLog "Creating air-gapped checkpoint VM '$vmName' off '$GoldenVhdx'..." -Level STEP
    New-VHD -Path $diffPath -ParentPath $GoldenVhdx -Differencing | Out-Null
    New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $settings.vm.memoryStartupBytes -VHDPath $diffPath | Out-Null
    # Air-gapped: remove default network adapter and enforce static memory
    Get-VMNetworkAdapter -VMName $vmName -ErrorAction SilentlyContinue | Remove-VMNetworkAdapter
    Set-VMMemory -VMName $vmName -DynamicMemoryEnabled $false
    Set-VM -Name $vmName -ProcessorCount $settings.vm.cpuCount -AutomaticCheckpointsEnabled $false -CheckpointType Standard
    Enable-VMIntegrationService -VMName $vmName -Name 'Guest Service Interface'
    Enable-VMIntegrationService -VMName $vmName -Name 'Time Synchronization'
    Start-VM -Name $vmName

    $deadline = (Get-Date).AddSeconds($settings.vm.bootTimeoutSec)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 8
        try {
            $v = Invoke-Command -VMName $vmName -Credential $cred -ConfigurationName 'PowerShell.7' -ScriptBlock { $PSVersionTable.PSVersion.Major } -ErrorAction Stop
            if ($v -eq 7) { $ready = $true; break }
        } catch { }
    }
    if (-not $ready) { throw "Checkpoint VM '$vmName' did not become reachable over PowerShell.7 VMBus." }

    Write-EvalLog "Waiting 30s for idle settle before taking '$snapName' Standard Checkpoint..." -Level STEP
    Start-Sleep -Seconds 30
    Checkpoint-VM -VMName $vmName -SnapshotName $snapName
    Write-EvalLog "Checkpoint '$snapName' created on air-gapped VM '$vmName'." -Level OK
}

# --- Mode dispatch ---
if (-not $IsoPath -and -not $IsoFolder) { $IsoFolder = Join-Path $repoRoot 'sources\iso' }

if ($ListEditions) {
    $isoList = @(if ($IsoFolder) { Get-ChildItem $IsoFolder -Filter '*.iso' -File } else { Get-Item $IsoPath })
    foreach ($iso in $isoList) {
        Write-Host "`n=== $($iso.Name) ===" -ForegroundColor Cyan
        $m = Mount-DiskImage -ImagePath $iso.FullName -PassThru
        try {
            $d = ($m | Get-Volume).DriveLetter + ':'
            $img = if (Test-Path "$d\sources\install.wim") { "$d\sources\install.wim" } else { "$d\sources\install.esd" }
            & dism.exe /English /Get-WimInfo /WimFile:"$img" | Where-Object { $_ -match ':' -or $_ -match '^\s*$' } | Write-Host
        } finally {
            Dismount-DiskImage -ImagePath $iso.FullName -ErrorAction SilentlyContinue | Out-Null
        }
    }
    return
}

$lastBuilt = $null
if ($IsoPath) {
    $lastBuilt = Build-OneGoldenImage -Iso $IsoPath -NameOverride $Name -EditionPattern $EditionPattern -IndexOverride $Index -Size $SizeGB
} else {
    $isos = @(Get-ChildItem -LiteralPath $IsoFolder -Filter '*.iso' -File)
    if ($isos.Count -eq 0) { throw "No *.iso files found in $IsoFolder." }
    foreach ($iso in $isos) {
        $lastBuilt = Build-OneGoldenImage -Iso $iso.FullName -EditionPattern $EditionPattern -IndexOverride $Index -Size $SizeGB
    }
}

if ($InitializeCheckpointVm -and $lastBuilt) {
    Initialize-AirGappedCheckpointVm -GoldenVhdx $lastBuilt
}
