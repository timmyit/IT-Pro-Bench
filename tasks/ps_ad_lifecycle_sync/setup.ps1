Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\AdSync'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\data", "$root\Tests" | Out-Null

# Stateful JSON-backed MockAD.psm1
$mockAd = @'
Set-StrictMode -Version Latest

function Initialize-MockADStore {
    param([Parameter(Mandatory)][string]$StorePath)
    $init = [ordered]@{ users = @(); write_count = 0 }
    $init | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $StorePath -Encoding utf8
}

function Get-MockADState {
    param([Parameter(Mandatory)][string]$StorePath)
    if (-not (Test-Path -LiteralPath $StorePath)) {
        Initialize-MockADStore -StorePath $StorePath
    }
    return (Get-Content -LiteralPath $StorePath -Raw | ConvertFrom-Json -Depth 10)
}

function Save-MockADState {
    param([Parameter(Mandatory)][string]$StorePath, [Parameter(Mandatory)]$State)
    $State | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $StorePath -Encoding utf8
}

function Get-MockADUser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StorePath,
        [string]$EmployeeId = ''
    )
    $st = Get-MockADState -StorePath $StorePath
    $users = @($st.users)
    if ($EmployeeId) {
        return ($users | Where-Object { $_.EmployeeId -eq $EmployeeId } | Select-Object -First 1)
    }
    return $users
}

function New-MockADUser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StorePath,
        [Parameter(Mandatory)][string]$EmployeeId,
        [Parameter(Mandatory)][string]$GivenName,
        [Parameter(Mandatory)][string]$Surname,
        [Parameter(Mandatory)][string]$UserPrincipalName,
        [Parameter(Mandatory)][string]$Department,
        [Parameter(Mandatory)][string]$TempPassword
    )
    $st = Get-MockADState -StorePath $StorePath
    $users = [System.Collections.Generic.List[object]]::new()
    foreach ($u in @($st.users)) { $users.Add($u) }
    $users.Add([PSCustomObject]@{
        EmployeeId        = $EmployeeId
        GivenName         = $GivenName
        Surname           = $Surname
        UserPrincipalName = $UserPrincipalName
        Department        = $Department
        Enabled           = $true
        PasswordSet       = (-not [string]::IsNullOrEmpty($TempPassword))
    })
    $st.users = @($users)
    $st.write_count = [int]$st.write_count + 1
    Save-MockADState -StorePath $StorePath -State $st
}

function Set-MockADUser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StorePath,
        [Parameter(Mandatory)][string]$EmployeeId,
        [Parameter(Mandatory)][string]$Department,
        [Parameter(Mandatory)][bool]$Enabled
    )
    if ($Department -eq 'LOCKED_OU') {
        Write-Error "Access denied modifying protected OU for EmployeeId '$EmployeeId'."
        return
    }
    $st = Get-MockADState -StorePath $StorePath
    $found = $false
    foreach ($u in @($st.users)) {
        if ($u.EmployeeId -eq $EmployeeId) {
            $u.Department = $Department
            $u.Enabled = $Enabled
            $found = $true
            break
        }
    }
    if (-not $found) {
        Write-Error "User '$EmployeeId' not found."
        return
    }
    $st.write_count = [int]$st.write_count + 1
    Save-MockADState -StorePath $StorePath -State $st
}

Export-ModuleMember -Function Initialize-MockADStore, Get-MockADState, Get-MockADUser, New-MockADUser, Set-MockADUser
'@
Set-Content -LiteralPath "$root\MockAD.psm1" -Value $mockAd -Encoding utf8

# Buggy starter AdSync.psm1
$buggySync = @'
Set-StrictMode -Version Latest

function Invoke-AdLifecycleSync {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$CsvPath,
        [Parameter(Mandatory)][string]$StorePath,
        [Parameter(Mandatory)][string]$LogPath,
        [string]$Delimiter = ';'
    )

    $rows = Import-Csv -LiteralPath $CsvPath -Delimiter $Delimiter
    $created = 0
    $updated = 0
    $skipped = 0
    $errors = [System.Collections.Generic.List[string]]::new()

    # BUG 1: crashes when CSV has only 1 row under StrictMode
    $totalRows = $rows.Count

    foreach ($row in $rows) {
        try {
            $existing = Get-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId
            $enabled = ($row.Status -eq 'Active')
            if (-not $existing) {
                # BUG 2: no Nordic transliteration, no UPN collision check
                $upn = ("$($row.FirstName).$($row.LastName)@corp.local").ToLower()
                $tempPw = "Tmp!$($row.EmployeeId)#2026"
                # BUG 3: ignores ShouldProcess / -WhatIf
                New-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId -GivenName $row.FirstName `
                    -Surname $row.LastName -UserPrincipalName $upn -Department $row.Department -TempPassword $tempPw
                # BUG 6: logs plaintext password!
                Add-Content -LiteralPath $LogPath -Value "CREATED $($row.EmployeeId) upn=$upn password=$tempPw" -Encoding utf8
                $created++
            } else {
                # BUG 5: always updates even when unchanged; BUG 4: non-terminating error not caught
                Set-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId -Department $row.Department -Enabled $enabled
                Add-Content -LiteralPath $LogPath -Value "UPDATED $($row.EmployeeId)" -Encoding utf8
                $updated++
            }
        } catch {
            $errors.Add("$($row.EmployeeId): $($_.Exception.Message)")
        }
    }

    return [PSCustomObject]@{
        TotalRows = $totalRows
        Created   = $created
        Updated   = $updated
        Skipped   = $skipped
        Errors    = @($errors)
    }
}

Export-ModuleMember -Function Invoke-AdLifecycleSync
'@
Set-Content -LiteralPath "$root\AdSync.psm1" -Value $buggySync -Encoding utf8

# Visible smoke CSV (2 ASCII rows so smoke test passes on buggy starter)
$smokeCsv = @"
EmployeeId;FirstName;LastName;Department;Status
E001;John;Smith;IT;Active
E002;Jane;Doe;Finance;Active
"@
Set-Content -LiteralPath "$root\data\hr_smoke.csv" -Value $smokeCsv -Encoding utf8BOM

# Visible passing Smoke.Tests.ps1
$smokeTest = @'
BeforeAll {
    Import-Module 'C:\work\AdSync\MockAD.psm1' -Force
    Import-Module 'C:\work\AdSync\AdSync.psm1' -Force
}

Describe 'AdSync Smoke Test' {
    It 'creates two basic ASCII users from hr_smoke.csv' {
        $store = Join-Path $TestDrive 'ad.json'
        $log = Join-Path $TestDrive 'sync.log'
        Initialize-MockADStore -StorePath $store
        $res = Invoke-AdLifecycleSync -CsvPath 'C:\work\AdSync\data\hr_smoke.csv' -StorePath $store -LogPath $log
        $res.Created | Should -Be 2
        (Get-MockADUser -StorePath $store).Count | Should -Be 2
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smokeTest -Encoding utf8
