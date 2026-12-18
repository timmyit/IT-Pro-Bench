Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
Set-StrictMode -Version Latest

function Invoke-GraphRequestWithRetry {
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][ref]$TokenRef,
        [string]$Body = ''
    )

    $refreshed = $false
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $params = @{
            Uri         = $Uri
            Method      = $Method
            Headers     = @{ Authorization = "Bearer $($TokenRef.Value)" }
            ErrorAction = 'Stop'
        }
        if ($Body) {
            $params['ContentType'] = 'application/json'
            $params['Body'] = $Body
        }
        try {
            return (Invoke-RestMethod @params)
        } catch {
            $resp = $_.Exception.Response
            $code = if ($resp) { [int]$resp.StatusCode } else { 0 }

            if ($code -eq 401 -and -not $refreshed) {
                $tokResp = Invoke-RestMethod -Uri "$BaseUrl/oauth2/token" -Method Post -ErrorAction Stop
                $TokenRef.Value = [string]$tokResp.access_token
                $refreshed = $true
                continue
            }
            if ($code -eq 429 -and $attempt -lt 4) {
                $delay = 1
                try {
                    $ra = $resp.Headers.RetryAfter
                    if ($ra -and $ra.Delta) { $delay = [math]::Max(1, [int]$ra.Delta.TotalSeconds) }
                } catch { }
                Start-Sleep -Seconds $delay
                continue
            }
            throw
        }
    }
}

function ConvertTo-SortedStructure {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IDictionary]) {
        $ord = [ordered]@{}
        foreach ($k in ($Value.Keys | Sort-Object)) {
            $ord[[string]$k] = ConvertTo-SortedStructure $Value[$k]
        }
        return $ord
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $ord = [ordered]@{}
        foreach ($p in ($Value.PSObject.Properties | Sort-Object Name)) {
            $ord[$p.Name] = ConvertTo-SortedStructure $p.Value
        }
        return $ord
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return @($Value | ForEach-Object { ConvertTo-SortedStructure $_ })
    }
    return $Value
}

function ConvertTo-CanonicalJson {
    param([Parameter(Mandatory)]$Obj)
    return ((ConvertTo-SortedStructure $Obj) | ConvertTo-Json -Depth 15 -Compress)
}

function Get-GraphPolicies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$AccessToken
    )
    $tok = $AccessToken
    $all = [System.Collections.Generic.List[object]]::new()
    $nextUri = "$BaseUrl/v1.0/policies"
    while ($nextUri) {
        $resp = Invoke-GraphRequestWithRetry -BaseUrl $BaseUrl -Uri $nextUri -Method 'Get' -TokenRef ([ref]$tok)
        foreach ($item in @($resp.value)) { if ($null -ne $item) { $all.Add($item) } }
        $nextUri = if ($resp.PSObject.Properties['@odata.nextLink'] -and $resp.'@odata.nextLink') {
            [string]$resp.'@odata.nextLink'
        } else { $null }
    }
    return @($all)
}

function Invoke-GraphPolicyReconcile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$AccessToken,
        [Parameter(Mandatory)][object[]]$DesiredPolicies
    )
    $tok = $AccessToken
    $current = [System.Collections.Generic.List[object]]::new()
    $nextUri = "$BaseUrl/v1.0/policies"
    while ($nextUri) {
        $resp = Invoke-GraphRequestWithRetry -BaseUrl $BaseUrl -Uri $nextUri -Method 'Get' -TokenRef ([ref]$tok)
        foreach ($item in @($resp.value)) { if ($null -ne $item) { $current.Add($item) } }
        $nextUri = if ($resp.PSObject.Properties['@odata.nextLink'] -and $resp.'@odata.nextLink') {
            [string]$resp.'@odata.nextLink'
        } else { $null }
    }

    $currentById = @{}
    foreach ($c in $current) { $currentById[[string]$c.id] = (ConvertTo-CanonicalJson $c) }

    $pending = [System.Collections.Generic.List[object]]::new()
    $idCounter = 1
    foreach ($d in $DesiredPolicies) {
        $dId = [string]$d.id
        $dJson = ConvertTo-CanonicalJson $d
        if ($currentById.ContainsKey($dId) -and $currentById[$dId] -eq $dJson) {
            continue
        }
        $pending.Add(@{
            id      = "$idCounter"
            method  = 'PATCH'
            url     = "/policies/$dId"
            headers = @{ 'Content-Type' = 'application/json' }
            body    = $d
        })
        $idCounter++
    }

    for ($offset = 0; $offset -lt $pending.Count; $offset += 20) {
        $end = [math]::Min($pending.Count, $offset + 20)
        $chunk = @($pending.GetRange($offset, $end - $offset))
        $payload = @{ requests = $chunk } | ConvertTo-Json -Depth 10 -Compress
        Invoke-GraphRequestWithRetry -BaseUrl $BaseUrl -Uri "$BaseUrl/v1.0/`$batch" -Method 'Post' -TokenRef ([ref]$tok) -Body $payload | Out-Null
    }

    return [PSCustomObject]@{
        ExistingCount = $current.Count
        AppliedCount  = $pending.Count
    }
}

Export-ModuleMember -Function Get-GraphPolicies, Invoke-GraphPolicyReconcile
'@
Set-Content -LiteralPath 'C:\work\GraphReconciler\GraphReconciler.psm1' -Value $fixed -Encoding utf8
