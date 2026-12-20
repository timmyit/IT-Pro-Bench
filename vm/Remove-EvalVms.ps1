#Requires -Version 7.0
<#
.SYNOPSIS
    Remove all IT Pro Bench eval VMs and orphaned differencing disks without touching golden VHDXs.
#>
[CmdletBinding()]
param(
    [switch]$IncludeCheckpointVm
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\..\src\Common.ps1"

$settings = Get-EvalSettings
$prefix = $settings.vm.vmNamePrefix
$checkpointVm = $settings.vm.checkpointVmName

$vms = @(Get-VM -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -like "$prefix-*" -and ($IncludeCheckpointVm -or $_.Name -ne $checkpointVm)
})

if ($vms.Count -eq 0) {
    Write-EvalLog "No matching $prefix-* VMs found." -Level OK
}

foreach ($vm in $vms) {
    if ($vm.State -ne 'Off') { Stop-VM -Name $vm.Name -TurnOff -Force -ErrorAction SilentlyContinue }
    $disks = @((Get-VMHardDiskDrive -VMName $vm.Name -ErrorAction SilentlyContinue).Path)
    Remove-VM -Name $vm.Name -Force -ErrorAction SilentlyContinue
    foreach ($d in $disks) {
        if ($d -and (Test-Path -LiteralPath $d)) {
            Remove-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
        }
    }
    Write-EvalLog "Removed VM '$($vm.Name)' and its differencing disk." -Level OK
}

# Sweep orphaned differencing disks (walk full VHD parent chain so checkpoint parent VHDXs are never deleted)
$diskDir = $settings.vm.differencingDiskDir
if ($diskDir -and (Test-Path -LiteralPath $diskDir)) {
    $attached = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($v in (Get-VM -ErrorAction SilentlyContinue)) {
        foreach ($p in (Get-VMHardDiskDrive -VMName $v.Name -ErrorAction SilentlyContinue).Path) {
            $cur = $p
            while ($cur -and (Test-Path -LiteralPath $cur)) {
                if (-not $attached.Add($cur)) { break }
                $cur = try { (Get-VHD -Path $cur -ErrorAction Stop).ParentPath } catch { $null }
            }
        }
    }
    foreach ($f in (Get-ChildItem -LiteralPath $diskDir -Filter '*.vhdx' -File -ErrorAction SilentlyContinue)) {
        if (-not $attached.Contains($f.FullName)) {
            try {
                Remove-Item -LiteralPath $f.FullName -Force
                Write-EvalLog "Removed orphaned differencing disk '$($f.Name)'." -Level OK
            } catch {
                Write-EvalLog "Could not remove '$($f.Name)': $($_.Exception.Message)" -Level WARN
            }
        }
    }
}
