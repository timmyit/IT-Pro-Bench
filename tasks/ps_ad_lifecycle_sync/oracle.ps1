Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixedModule = @'
Set-StrictMode -Version Latest

function ConvertTo-AsciiNamePart {
    param([Parameter(Mandatory)][string]$Value)
    $s = $Value.Trim().ToLowerInvariant()
    $s = $s.Replace('å', 'a').Replace('ä', 'a').Replace('ö', 'o')
    $s = $s.Replace('ø', 'o').Replace('æ', 'ae').Replace('é', 'e').Replace('ü', 'u')
    $s = [regex]::Replace($s, '[^a-z0-9]', '')
    return $s
}

function Resolve-UniqueUpn {
    param(
        [Parameter(Mandatory)][string]$FirstName,
        [Parameter(Mandatory)][string]$LastName,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$UsedUpns
    )
    $base = "$(ConvertTo-AsciiNamePart $FirstName).$(ConvertTo-AsciiNamePart $LastName)"
    $candidate = "$base@corp.local"
    $suffix = 2
    while ($UsedUpns.Contains($candidate)) {
        $candidate = "$base$suffix@corp.local"
        $suffix++
    }
    [void]$UsedUpns.Add($candidate)
    return $candidate
}

function Invoke-AdLifecycleSync {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$CsvPath,
        [Parameter(Mandatory)][string]$StorePath,
        [Parameter(Mandatory)][string]$LogPath,
        [string]$Delimiter = ';'
    )

    $rows = @(Import-Csv -LiteralPath $CsvPath -Delimiter $Delimiter)
    $created = 0
    $updated = 0
    $skipped = 0
    $errors = [System.Collections.Generic.List[string]]::new()

    $usedUpns = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($u in @(Get-MockADUser -StorePath $StorePath)) {
        if ($u.UserPrincipalName) { [void]$usedUpns.Add([string]$u.UserPrincipalName) }
    }

    foreach ($row in $rows) {
        try {
            $existing = Get-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId
            $enabled = ($row.Status -eq 'Active')

            if (-not $existing) {
                $upn = Resolve-UniqueUpn -FirstName $row.FirstName -LastName $row.LastName -UsedUpns $usedUpns
                $tempPw = "Tmp!$($row.EmployeeId)#2026"
                if ($PSCmdlet.ShouldProcess($row.EmployeeId, "Create AD user $upn")) {
                    New-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId -GivenName $row.FirstName `
                        -Surname $row.LastName -UserPrincipalName $upn -Department $row.Department -TempPassword $tempPw -ErrorAction Stop
                    Add-Content -LiteralPath $LogPath -Value "CREATED $($row.EmployeeId) upn=$upn" -Encoding utf8
                    $created++
                }
            } else {
                $needsUpdate = ([string]$existing.Department -ne [string]$row.Department) -or ([bool]$existing.Enabled -ne $enabled)
                if (-not $needsUpdate) {
                    $skipped++
                    continue
                }
                if ($PSCmdlet.ShouldProcess($row.EmployeeId, "Update AD user")) {
                    Set-MockADUser -StorePath $StorePath -EmployeeId $row.EmployeeId -Department $row.Department -Enabled $enabled -ErrorAction Stop
                    Add-Content -LiteralPath $LogPath -Value "UPDATED $($row.EmployeeId) dept=$($row.Department) enabled=$enabled" -Encoding utf8
                    $updated++
                }
            }
        } catch {
            $errors.Add("$($row.EmployeeId): $($_.Exception.Message)")
        }
    }

    return [PSCustomObject]@{
        TotalRows = $rows.Count
        Created   = $created
        Updated   = $updated
        Skipped   = $skipped
        Errors    = @($errors)
    }
}

Export-ModuleMember -Function Invoke-AdLifecycleSync
'@

Set-Content -LiteralPath 'C:\work\AdSync\AdSync.psm1' -Value $fixedModule -Encoding utf8
