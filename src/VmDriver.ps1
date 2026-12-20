#Requires -Version 7.0
<#
.SYNOPSIS
    Hyper-V + PowerShell Direct (VMBus) VM driver for IT Pro Bench.
    Supports Standard Checkpoint & Differencing VHDX reset modes, stateless child pwsh execution,
    hard process-tree timeouts, and automatic reconnect on model-initiated reboots.
#>

Set-StrictMode -Version Latest

. "$PSScriptRoot\Common.ps1"

function Sync-EvalGuestClock {
    [CmdletBinding()]
    param(
        [string]$VmName = '',
        [PSCredential]$Credential = $null,
        $Session = $null
    )
    $utcNow = [DateTime]::UtcNow
    $sb = {
        param([DateTime]$Utc)
        Set-Date -Date $Utc.ToLocalTime() | Out-Null
    }
    if ($Session) {
        Invoke-Command -Session $Session -ScriptBlock $sb -ArgumentList $utcNow -ErrorAction SilentlyContinue
    } else {
        Invoke-Command -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ScriptBlock $sb -ArgumentList $utcNow -ErrorAction SilentlyContinue
    }
}

function Wait-EvalGuestSettled {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][PSCredential]$Credential,
        [Parameter(Mandatory)][datetime]$Deadline,
        [int]$MinDwellSec = 15,
        [string]$LogFile
    )
    if ($MinDwellSec -gt 0) { Start-Sleep -Seconds $MinDwellSec }
    $quiesceCap = (Get-Date).AddSeconds(60)
    if ($quiesceCap -gt $Deadline) { $quiesceCap = $Deadline }

    $calm = 0; $unreachable = 0
    while ((Get-Date) -lt $quiesceCap) {
        $cpu = try {
            Invoke-Command -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ErrorAction Stop -ScriptBlock {
                (Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Measure-Object -Property LoadPercentage -Average).Average
            }
        } catch { $null }

        if ($null -eq $cpu) {
            $unreachable++
            if ($unreachable -ge 5) { return }
            $calm = 0
        } elseif ($cpu -le 25) {
            $unreachable = 0; $calm++
            if ($calm -ge 2) { return }
        } else {
            $unreachable = 0; $calm = 0
        }
        Start-Sleep -Seconds 5
    }
}

function Wait-EvalGuestReady {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][PSCredential]$Credential,
        [int]$TimeoutSec = 180,
        [int]$MinDwellSec = 10,
        [switch]$SkipSettle,
        [string]$LogFile
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $reachable = $false
    $recoverAttempts = 0

    while ((Get-Date) -lt $deadline) {
        try {
            $ok = Invoke-Command -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' `
                -ScriptBlock { 'ready' } -ErrorAction Stop
            if ($ok -eq 'ready') { $reachable = $true; break }
        } catch {
            $vmState = try { (Get-VM -Name $VmName -ErrorAction Stop).State.ToString() } catch { $null }
            switch ($vmState) {
                { $_ -in 'Off', 'Saved', 'FastSaved' } {
                    if ($recoverAttempts -ge 2) {
                        throw "Guest '$VmName' stayed $vmState after $recoverAttempts start attempts."
                    }
                    $recoverAttempts++
                    Write-EvalLog "Guest '$VmName' is $vmState — starting (attempt $recoverAttempts/2)." -Level WARN -LogFile $LogFile
                    Start-VM -Name $VmName -ErrorAction SilentlyContinue
                }
                { $_ -in 'Paused', 'Pausing' } {
                    Write-EvalLog "Guest '$VmName' is PAUSED — resuming." -Level WARN -LogFile $LogFile
                    Resume-VM -Name $VmName -ErrorAction SilentlyContinue
                }
                default { }
            }
            Start-Sleep -Seconds 2
        }
    }

    if (-not $reachable) {
        throw "Guest '$VmName' not reachable over PowerShell.7 VMBus within ${TimeoutSec}s."
    }

    if (-not $SkipSettle) {
        Wait-EvalGuestSettled -VmName $VmName -Credential $Credential -Deadline $deadline -MinDwellSec $MinDwellSec -LogFile $LogFile
    }
    return $true
}

function New-EvalDifferencingVM {
    <#
    .SYNOPSIS
        Create a fresh, air-gapped disposable VM off a read-only golden VHDX.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Settings,
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$GoldenVhdx,
        [string]$SwitchName = '',
        [string]$LogFile
    )

    if (-not (Test-Path -LiteralPath $GoldenVhdx)) {
        throw "Golden VHDX missing: $GoldenVhdx. Run .\vm\Build-GoldenImage.ps1 first."
    }

    $vmName = "$($Settings.vm.vmNamePrefix)-$RunId"
    if ($vmName.Length -gt 90) {
        $sha = [System.Security.Cryptography.SHA1]::Create()
        $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($RunId))) -replace '-', '').Substring(0, 8).ToLower()
        $keep = 90 - "$($Settings.vm.vmNamePrefix)-".Length - 9
        $vmName = "$($Settings.vm.vmNamePrefix)-$($RunId.Substring(0, $keep))~$hash"
    }

    $diskDir = $Settings.vm.differencingDiskDir
    if (-not (Test-Path -LiteralPath $diskDir)) { New-Item -ItemType Directory -Force -Path $diskDir | Out-Null }
    $diffPath = Join-Path $diskDir "$vmName.vhdx"

    if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
        Remove-EvalDifferencingVM -VmName $vmName -LogFile $LogFile
    }
    if (Test-Path -LiteralPath $diffPath) { Remove-Item -LiteralPath $diffPath -Force }

    # Memory gate: wait for free RAM + 1 GB headroom
    $needBytes = [long]$Settings.vm.memoryStartupBytes
    $memDeadline = (Get-Date).AddMinutes(10)
    while ($true) {
        $os = Get-CimInstance Win32_OperatingSystem
        $freeBytes = [long]$os.FreePhysicalMemory * 1KB
        if ($freeBytes -gt ($needBytes + 1GB)) { break }
        if ((Get-Date) -gt $memDeadline) {
            throw "Host memory exhausted: $([math]::Round($freeBytes/1GB,1)) GB free, need $([math]::Round($needBytes/1GB,1)) GB + 1 GB headroom."
        }
        Write-EvalLog "Host memory low ($([math]::Round($freeBytes/1GB,1)) GB free) — waiting..." -Level WARN -LogFile $LogFile
        Start-Sleep -Seconds 15
    }

    New-VHD -Path $diffPath -ParentPath $GoldenVhdx -Differencing | Out-Null
    try {
        if (-not [string]::IsNullOrWhiteSpace($SwitchName)) {
            New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $Settings.vm.memoryStartupBytes `
                -VHDPath $diffPath -SwitchName $SwitchName | Out-Null
        } else {
            New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $Settings.vm.memoryStartupBytes `
                -VHDPath $diffPath | Out-Null
            Get-VMNetworkAdapter -VMName $vmName -ErrorAction SilentlyContinue | Remove-VMNetworkAdapter
        }
        Set-VMMemory -VMName $vmName -DynamicMemoryEnabled $false
        Set-VM -Name $vmName -ProcessorCount $Settings.vm.cpuCount -AutomaticCheckpointsEnabled $false -CheckpointType Disabled
        Enable-VMIntegrationService -VMName $vmName -Name 'Guest Service Interface'
        Enable-VMIntegrationService -VMName $vmName -Name 'Time Synchronization'
        Start-VM -Name $vmName
    } catch {
        try { if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { Remove-VM -Name $vmName -Force } } catch { }
        try { if (Test-Path -LiteralPath $diffPath) { Remove-Item -LiteralPath $diffPath -Force } } catch { }
        throw
    }

    return [PSCustomObject]@{ VMName = $vmName; DiffDisk = $diffPath }
}

function Remove-EvalDifferencingVM {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [string]$LogFile
    )
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) { return }
    if ($vm.State -ne 'Off') { Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue }
    $disks = @((Get-VMHardDiskDrive -VMName $VmName -ErrorAction SilentlyContinue).Path)
    Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue
    foreach ($d in $disks) {
        if ($d -and (Test-Path -LiteralPath $d)) {
            Remove-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
        }
    }
}

function Reset-EvalVM {
    <#
    .SYNOPSIS
        Restore a clean VM state using either Standard Checkpoint (fast ~3-6s) or fresh Differencing VHDX.
        Pass -ReturnSession to reuse the opened PowerShell.7 session and avoid redundant VMBus handshakes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [string]$SnapshotName = 'GoldenClean',
        [Parameter(Mandatory)][PSCredential]$Credential,
        [ValidateSet('Checkpoint', 'Differencing')][string]$ResetMode = 'Checkpoint',
        $Settings = $null,
        [string]$GoldenVhdx = '',
        [string]$RunId = '',
        [int]$TimeoutSec = 120,
        [switch]$ReturnSession,
        [string]$LogFile
    )

    if ($ResetMode -eq 'Differencing') {
        if (-not $Settings -or -not $GoldenVhdx) {
            throw "ResetMode 'Differencing' requires -Settings and -GoldenVhdx."
        }
        $rid = if ($RunId) { $RunId } else { [Guid]::NewGuid().ToString('N').Substring(0, 10) }
        $created = New-EvalDifferencingVM -Settings $Settings -RunId $rid -GoldenVhdx $GoldenVhdx -LogFile $LogFile
        Wait-EvalGuestReady -VmName $created.VMName -Credential $Credential -TimeoutSec ([math]::Max($TimeoutSec, 240)) -MinDwellSec 4 -SkipSettle -LogFile $LogFile | Out-Null
        Start-Sleep -Seconds 4
        if ($ReturnSession) {
            $sess = New-EvalGuestSession -VmName $created.VMName -Credential $Credential -LogFile $LogFile
            Sync-EvalGuestClock -Session $sess
            return [PSCustomObject]@{ vm_name = $created.VMName; session = $sess }
        }
        Sync-EvalGuestClock -VmName $created.VMName -Credential $Credential
        return $created.VMName
    }

    # Standard Checkpoint restore (use string names for Hyper-V WinPS compatibility in pwsh 7)
    try {
        Restore-VMSnapshot -VMName $VmName -Name $SnapshotName -Confirm:$false -ErrorAction Stop
    } catch {
        Write-EvalLog "Restore-VMSnapshot failed on '$VmName' ($($_.Exception.Message)) — forcing VM off and retrying..." -Level WARN -LogFile $LogFile
        Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        Restore-VMSnapshot -VMName $VmName -Name $SnapshotName -Confirm:$false -ErrorAction Stop
    }
    $state = (Get-VM -Name $VmName).State.ToString()
    if ($state -ne 'Running') {
        Start-VM -Name $VmName
    }

    if ($ReturnSession) {
        $deadline = (Get-Date).AddSeconds($TimeoutSec)
        $sess = $null
        while ((Get-Date) -lt $deadline) {
            try {
                $sess = New-PSSession -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ErrorAction Stop
                break
            } catch {
                Start-Sleep -Seconds 2
            }
        }
        if (-not $sess) {
            throw "Guest '$VmName' not reachable over PowerShell.7 VMBus within ${TimeoutSec}s after checkpoint restore."
        }
        Sync-EvalGuestClock -Session $sess
        return [PSCustomObject]@{ vm_name = $VmName; session = $sess }
    }

    Wait-EvalGuestReady -VmName $VmName -Credential $Credential -TimeoutSec $TimeoutSec -SkipSettle -LogFile $LogFile | Out-Null
    Sync-EvalGuestClock -VmName $VmName -Credential $Credential
    return $VmName
}

function New-EvalGuestSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][PSCredential]$Credential,
        [string]$LogFile
    )
    for ($try = 1; $try -le 3; $try++) {
        try {
            return (New-PSSession -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ErrorAction Stop)
        } catch {
            Write-EvalLog "PowerShell.7 session to '$VmName' not ready (attempt $try/3): $($_.Exception.Message)" -Level WARN -LogFile $LogFile
            Start-Sleep -Seconds 5
        }
    }
    return (New-PSSession -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ErrorAction Stop)
}

function Invoke-GuestPwsh {
    <#
    .SYNOPSIS
        Execute a PowerShell 7 command inside C:\work via an isolated child pwsh process with hard timeout,
        process-tree termination, output truncation (8,000 chars), and reboot-drop recovery.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$Command,
        [int]$TimeoutSec = 45,
        [string]$WorkingDirectory = 'C:\work',
        [string]$VmName = '',
        [PSCredential]$Credential = $null,
        [int]$MaxOutputChars = 8000,
        [string]$LogFile
    )

    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Command))

    $job = Invoke-Command -Session $Session -AsJob -ScriptBlock {
        param([string]$EncodedCmd, [int]$Timeout, [string]$WorkDir)

        if (-not (Test-Path -LiteralPath $WorkDir)) {
            New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
        }

        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = 'C:\Program Files\PowerShell\7\pwsh.exe'
        $psi.Arguments = "-NoProfile -NonInteractive -OutputFormat Text -ExecutionPolicy Bypass -EncodedCommand $EncodedCmd"
        $psi.WorkingDirectory = $WorkDir
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $cleanCliXml = {
            param([string]$Text)
            if ([string]::IsNullOrEmpty($Text)) { return '' }
            if ($Text -notmatch '#<\s*CLIXML') { return $Text }
            $cleaned = $Text -replace '(?s)#<\s*CLIXML\s*<Objs[^>]*>.*?</Objs>', {
                param($m)
                $sb = [System.Text.StringBuilder]::new()
                foreach ($sm in [regex]::Matches($m.Value, '<S S="(?:Error|Warning)">(.*?)</S>')) {
                    $line = [System.Net.WebUtility]::HtmlDecode($sm.Groups[1].Value) -replace '_x000D__x000A_', "`n" -replace '_x001B_\[[0-9;]*m', ''
                    [void]$sb.Append($line)
                }
                return $sb.ToString()
            }
            return $cleaned.Trim()
        }

        $proc = [System.Diagnostics.Process]::new()
        $proc.StartInfo = $psi
        [void]$proc.Start()

        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()

        $exited = $proc.WaitForExit($Timeout * 1000)
        if (-not $exited) {
            try { & taskkill.exe /PID $proc.Id /T /F 2>$null | Out-Null } catch { }
            try { $proc.Kill($true) } catch { }
            $outPartial = try { if ($stdoutTask.Wait(1000)) { $stdoutTask.Result } else { '' } } catch { '' }
            $errPartial = try { if ($stderrTask.Wait(1000)) { $stderrTask.Result } else { '' } } catch { '' }
            $combined = ($outPartial + "`n" + $errPartial).Trim()
            $msg = "[TIMEOUT after ${Timeout}s]"
            if ($combined) { $msg = "$combined`n$msg" }
            return [PSCustomObject]@{ returncode = 124; output = $msg; timed_out = $true }
        }

        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = & $cleanCliXml ($stderrTask.GetAwaiter().GetResult())
        $combined = if ($stdout -and $stderr) { "$stdout`n$stderr" } elseif ($stdout) { $stdout } else { $stderr }

        return [PSCustomObject]@{
            returncode = [int]$proc.ExitCode
            output     = if ($null -ne $combined) { $combined.TrimEnd() } else { '' }
            timed_out  = $false
        }
    } -ArgumentList $encoded, $TimeoutSec, $WorkingDirectory

    $done = Wait-Job -Job $job -Timeout ($TimeoutSec + 15)
    $sessionBroken = $false
    $result = $null

    if ($null -eq $done) {
        Stop-Job -Job $job -ErrorAction SilentlyContinue
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        $sessionBroken = $true
        $result = [ordered]@{
            returncode = 124
            output     = "[TIMEOUT after ${TimeoutSec}s (host watchdog)]"
            timed_out  = $true
            session    = $Session
        }
    } else {
        try {
            $raw = Receive-Job -Job $job -ErrorAction Stop
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            if ($null -eq $raw) {
                $sessionBroken = $true
                $result = [ordered]@{ returncode = 1; output = '[Session closed during command execution]'; timed_out = $false; session = $Session }
            } else {
                $outText = [string]$raw.output
                if ($outText.Length -gt $MaxOutputChars) {
                    $half = [int][math]::Floor($MaxOutputChars / 2)
                    $omitted = $outText.Length - ($half * 2)
                    $outText = $outText.Substring(0, $half) + "`n... [truncated $omitted chars] ...`n" + $outText.Substring($outText.Length - $half)
                }
                $result = [ordered]@{
                    returncode = [int]$raw.returncode
                    output     = $outText
                    timed_out  = [bool]$raw.timed_out
                    session    = $Session
                }
            }
        } catch {
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            $sessionBroken = $true
            $result = [ordered]@{
                returncode = 1
                output     = "[Guest session interrupted (possible guest reboot): $($_.Exception.Message)]"
                timed_out  = $false
                session    = $Session
            }
        }
    }

    if ($sessionBroken -and $VmName -and $Credential) {
        Write-EvalLog "Rebuilding PowerShell.7 session to '$VmName' after interruption/timeout..." -Level WARN -LogFile $LogFile
        try { Remove-PSSession -Session $Session -ErrorAction SilentlyContinue } catch { }
        Wait-EvalGuestReady -VmName $VmName -Credential $Credential -TimeoutSec 120 -SkipSettle -LogFile $LogFile | Out-Null
        $result['session'] = New-EvalGuestSession -VmName $VmName -Credential $Credential -LogFile $LogFile
    }

    return $result
}

function Copy-ToGuest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$LocalPath,
        [Parameter(Mandatory)][string]$GuestPath
    )
    Copy-Item -ToSession $Session -Path $LocalPath -Destination $GuestPath -Force -Recurse
}

function Copy-FromGuest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$GuestPath,
        [Parameter(Mandatory)][string]$LocalPath
    )
    Copy-Item -FromSession $Session -Path $GuestPath -Destination $LocalPath -Force -Recurse
}

function Restart-EvalVMAndWait {
    <#
    .SYNOPSIS
        Gracefully restart the guest from inside (Restart-Computer -Force), verify LastBootUpTime
        strictly advanced, settle, and return a fresh PowerShell.7 session.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][PSCredential]$Credential,
        $Session = $null,
        [int]$TimeoutSec = 180,
        [string]$LogFile
    )

    $beforeBoot = try {
        Invoke-Command -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ScriptBlock {
            (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
        } -ErrorAction Stop
    } catch { $null }

    if ($Session) {
        Invoke-Command -Session $Session -ScriptBlock { Restart-Computer -Force } -ErrorAction SilentlyContinue
        Remove-PSSession -Session $Session -ErrorAction SilentlyContinue
    } else {
        Invoke-Command -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ScriptBlock {
            Restart-Computer -Force
        } -ErrorAction SilentlyContinue
    }

    Start-Sleep -Seconds 6
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $booted = $false
    $sess = $null

    while ((Get-Date) -lt $deadline) {
        try {
            $cand = New-PSSession -VMName $VmName -Credential $Credential -ConfigurationName 'PowerShell.7' -ErrorAction Stop
            $afterBoot = Invoke-Command -Session $cand -ScriptBlock {
                (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
            } -ErrorAction Stop
            if ($null -eq $beforeBoot -or $afterBoot -gt $beforeBoot) {
                $sess = $cand
                $booted = $true
                break
            }
            Remove-PSSession -Session $cand -ErrorAction SilentlyContinue
        } catch {
            $vmState = try { (Get-VM -Name $VmName -ErrorAction Stop).State.ToString() } catch { $null }
            if ($vmState -in @('Off', 'Saved')) {
                Start-VM -Name $VmName -ErrorAction SilentlyContinue
            }
        }
        Start-Sleep -Seconds 2
    }

    if (-not $booted -or -not $sess) {
        throw "Guest '$VmName' did not complete reboot within ${TimeoutSec}s."
    }

    # Brief settle for automatic Windows services to finish starting after PowerShell.7 comes online
    Start-Sleep -Seconds 5
    Sync-EvalGuestClock -Session $sess
    return $sess
}

function Save-EvalGuestScreenshot {
    <#
    .SYNOPSIS
        Capture a Hyper-V VM console thumbnail as a .bmp using pure byte I/O.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VmName,
        [Parameter(Mandatory)][string]$OutPath,
        [int]$Width = 1024
    )
    try {
        $vm = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'"
        $svc = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_VirtualSystemManagementService
        $video = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VideoHead | Select-Object -First 1
        if (-not $video -or -not $video.CurrentHorizontalResolution) { return $false }
        $h = [int]($Width * $video.CurrentVerticalResolution / $video.CurrentHorizontalResolution)
        $img = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage `
            -Arguments @{ TargetSystem = $vm; WidthPixels = [uint16]$Width; HeightPixels = [uint16]$h }
        if ($img.ReturnValue -ne 0 -or -not $img.ImageData) { return $false }

        $px = [byte[]]$img.ImageData
        $rowBytes = $Width * 2
        $pad = (4 - ($rowBytes % 4)) % 4
        if ($px.Length -lt $rowBytes * $h) { return $false }

        $ms = [System.IO.MemoryStream]::new()
        $bw = [System.IO.BinaryWriter]::new($ms)
        $imgSize = ($rowBytes + $pad) * $h
        $offBits = 14 + 40 + 12
        $bw.Write([byte]0x42); $bw.Write([byte]0x4D)
        $bw.Write([uint32]($offBits + $imgSize)); $bw.Write([uint32]0); $bw.Write([uint32]$offBits)
        $bw.Write([uint32]40); $bw.Write([int32]$Width); $bw.Write([int32]$h)
        $bw.Write([uint16]1); $bw.Write([uint16]16); $bw.Write([uint32]3)
        $bw.Write([uint32]$imgSize); $bw.Write([int32]2835); $bw.Write([int32]2835)
        $bw.Write([uint32]0); $bw.Write([uint32]0)
        $bw.Write([uint32]0xF800); $bw.Write([uint32]0x07E0); $bw.Write([uint32]0x001F)
        $padBytes = [byte[]]::new($pad)
        for ($row = $h - 1; $row -ge 0; $row--) {
            $bw.Write($px, $row * $rowBytes, $rowBytes)
            if ($pad) { $bw.Write($padBytes) }
        }
        $bw.Flush()
        [System.IO.File]::WriteAllBytes($OutPath, $ms.ToArray())
        $bw.Dispose(); $ms.Dispose()
        return $true
    } catch { return $false }
}
