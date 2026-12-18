#Requires -Version 7.0
BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\VmDriver.ps1')
    $script:Settings = Get-EvalSettings
    $script:VmName = $script:Settings.vm.checkpointVmName
    $script:SnapshotName = $script:Settings.vm.snapshotName
    $script:Cred = Get-EvalGuestCredential -Settings $script:Settings
}

Describe 'VmDriver Hyper-V Integration' -Tag 'HyperV' {
    It 'restores GoldenClean checkpoint quickly and exposes PowerShell 7 over VMBus' {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Reset-EvalVM -VmName $script:VmName -SnapshotName $script:SnapshotName -Credential $script:Cred | Out-Null
        $sw.Stop()
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 20

        $sess = New-EvalGuestSession -VmName $script:VmName -Credential $script:Cred
        try {
            $r = Invoke-GuestPwsh -Session $sess -Command '$PSVersionTable.PSVersion.Major' -TimeoutSec 15
            $r.returncode | Should -Be 0
            $r.output.Trim() | Should -Be '7'
        } finally {
            Remove-PSSession $sess -ErrorAction SilentlyContinue
        }
    }

    It 'enforces hard command timeout and returns exit code 124' {
        $sess = New-EvalGuestSession -VmName $script:VmName -Credential $script:Cred
        try {
            $r = Invoke-GuestPwsh -Session $sess -Command 'Start-Sleep -Seconds 30' -TimeoutSec 3 -VmName $script:VmName -Credential $script:Cred
            $r.returncode | Should -Be 124
            $r.output | Should -Match 'TIMEOUT'
        } finally {
            Remove-PSSession $sess -ErrorAction SilentlyContinue
        }
    }

    It 'confirms air-gapped isolation (zero external network adapters)' {
        $sess = New-EvalGuestSession -VmName $script:VmName -Credential $script:Cred
        try {
            $r = Invoke-GuestPwsh -Session $sess -Command '(Get-NetAdapter -ErrorAction SilentlyContinue).Count' -TimeoutSec 15
            $r.returncode | Should -Be 0
            [int]$r.output.Trim() | Should -Be 0
        } finally {
            Remove-PSSession $sess -ErrorAction SilentlyContinue
        }
    }

    It 'wipes dirty state cleanly on Reset-EvalVM and isolates shell variables across calls' {
        $sess = New-EvalGuestSession -VmName $script:VmName -Credential $script:Cred
        try {
            $r1 = Invoke-GuestPwsh -Session $sess -Command '$leaked = "oops"; Set-Content C:\work\dirty.txt "dirty"' -TimeoutSec 15
            $r1.returncode | Should -Be 0
            $r2 = Invoke-GuestPwsh -Session $sess -Command 'if ($leaked) { "LEAKED" } else { "CLEAN" }' -TimeoutSec 15
            $r2.output.Trim() | Should -Be 'CLEAN'
        } finally {
            Remove-PSSession $sess -ErrorAction SilentlyContinue
        }

        Reset-EvalVM -VmName $script:VmName -SnapshotName $script:SnapshotName -Credential $script:Cred | Out-Null
        $sess2 = New-EvalGuestSession -VmName $script:VmName -Credential $script:Cred
        try {
            $r3 = Invoke-GuestPwsh -Session $sess2 -Command 'Test-Path C:\work\dirty.txt' -TimeoutSec 15
            $r3.output.Trim() | Should -Be 'False'
        } finally {
            Remove-PSSession $sess2 -ErrorAction SilentlyContinue
        }
    }
}
