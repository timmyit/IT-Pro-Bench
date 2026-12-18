Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\GraphReconciler'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

# In-process ThreadJob HttpListener mock Graph server
$mockGraph = @'
Set-StrictMode -Version Latest

function Start-MockGraphServer {
    param(
        [object[]]$InitialPolicies = @(),
        [int]$PageSize = 2,
        [int]$Fail429Count = 0,
        [switch]$RequireTokenRefresh
    )

    $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $tcp.Start()
    $port = $tcp.LocalEndpoint.Port
    $tcp.Stop()

    $state = [hashtable]::Synchronized(@{
        policies        = [System.Collections.ArrayList]::new()
        batch_sizes     = [System.Collections.ArrayList]::new()
        write_ops       = 0
        rem_429         = $Fail429Count
        valid_token     = if ($RequireTokenRefresh) { 'fresh_tok_2' } else { 'tok_1' }
        token_refreshes = 0
        stop            = $false
    })
    foreach ($p in $InitialPolicies) { [void]$state.policies.Add($p) }

    $job = Start-ThreadJob -ScriptBlock {
        param($Port, $St, $PgSize)
        $http = [System.Net.HttpListener]::new()
        $http.Prefixes.Add("http://127.0.0.1:$Port/")
        $http.Start()
        try {
            while (-not $St.stop) {
                $ar = $http.BeginGetContext($null, $null)
                while (-not $ar.AsyncWaitHandle.WaitOne(100)) {
                    if ($St.stop) { return }
                }
                $ctx = try { $http.EndGetContext($ar) } catch { break }
                $req = $ctx.Request
                $res = $ctx.Response
                $path = $req.Url.AbsolutePath

                if ($path -eq '/oauth2/token' -and $req.HttpMethod -eq 'POST') {
                    $St.token_refreshes = [int]$St.token_refreshes + 1
                    $body = (@{ access_token = $St.valid_token } | ConvertTo-Json -Compress)
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
                    $res.StatusCode = 200
                    $res.ContentType = 'application/json'
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                    continue
                }

                # Check bearer token
                $auth = $req.Headers['Authorization']
                if ($auth -ne "Bearer $($St.valid_token)") {
                    $res.StatusCode = 401
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"error":"token_expired"}')
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                    continue
                }

                # Simulated 429 throttling
                if ($St.rem_429 -gt 0) {
                    $St.rem_429 = [int]$St.rem_429 - 1
                    $res.StatusCode = 429
                    $res.Headers.Add('Retry-After', '1')
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"error":"throttled"}')
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                    continue
                }

                if ($path -eq '/v1.0/policies' -and $req.HttpMethod -eq 'GET') {
                    $skip = 0
                    if ($req.QueryString['skip']) { $skip = [int]$req.QueryString['skip'] }
                    $all = @($St.policies)
                    $end = [math]::Min($all.Count, $skip + $PgSize)
                    $slice = if ($skip -lt $all.Count) { @($all[$skip..($end - 1)]) } else { @() }
                    $payload = [ordered]@{ value = $slice }
                    if ($end -lt $all.Count) {
                        $payload['@odata.nextLink'] = "http://127.0.0.1:$Port/v1.0/policies?skip=$end"
                    }
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 15 -Compress))
                    $res.StatusCode = 200
                    $res.ContentType = 'application/json'
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                    continue
                }

                if ($path -eq '/v1.0/$batch' -and $req.HttpMethod -eq 'POST') {
                    $reader = [System.IO.StreamReader]::new($req.InputStream, [System.Text.Encoding]::UTF8)
                    $raw = $reader.ReadToEnd()
                    $reader.Dispose()
                    $parsed = $raw | ConvertFrom-Json -Depth 15
                    $reqs = @($parsed.requests)
                    [void]$St.batch_sizes.Add($reqs.Count)

                    if ($reqs.Count -gt 20) {
                        $res.StatusCode = 400
                        $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"error":"batch exceeds 20 items"}')
                        $res.OutputStream.Write($bytes, 0, $bytes.Length)
                        $res.Close()
                        continue
                    }

                    $responses = @()
                    foreach ($item in $reqs) {
                        $St.write_ops = [int]$St.write_ops + 1
                        $pol = $item.body
                        $existingIdx = -1
                        for ($i = 0; $i -lt $St.policies.Count; $i++) {
                            if ($St.policies[$i].id -eq $pol.id) { $existingIdx = $i; break }
                        }
                        if ($existingIdx -ge 0) { $St.policies[$existingIdx] = $pol } else { [void]$St.policies.Add($pol) }
                        $responses += @{ id = $item.id; status = 200 }
                    }

                    $bytes = [System.Text.Encoding]::UTF8.GetBytes((@{ responses = $responses } | ConvertTo-Json -Depth 10 -Compress))
                    $res.StatusCode = 200
                    $res.ContentType = 'application/json'
                    $res.OutputStream.Write($bytes, 0, $bytes.Length)
                    $res.Close()
                    continue
                }

                $res.StatusCode = 404
                $res.Close()
            }
        } finally {
            $http.Stop()
            $http.Close()
        }
    } -ArgumentList $port, $state, $PageSize

    Start-Sleep -Milliseconds 200
    return [PSCustomObject]@{
        BaseUrl = "http://127.0.0.1:$port"
        State   = $state
        Job     = $job
    }
}

function Stop-MockGraphServer {
    param([Parameter(Mandatory)]$Server)
    $Server.State.stop = $true
    Wait-Job -Job $Server.Job -Timeout 5 | Out-Null
    Remove-Job -Job $Server.Job -Force -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function Start-MockGraphServer, Stop-MockGraphServer
'@
Set-Content -LiteralPath "$root\MockGraph.psm1" -Value $mockGraph -Encoding utf8

# Buggy starter GraphReconciler.psm1
$buggy = @'
Set-StrictMode -Version Latest

function Get-GraphPolicies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$AccessToken
    )
    # BUG 1: ignores @odata.nextLink, BUG 2/3: no 429 retry or 401 refresh
    $resp = Invoke-RestMethod -Uri "$BaseUrl/v1.0/policies" -Headers @{ Authorization = "Bearer $AccessToken" } -Method Get
    return @($resp.value)
}

function Invoke-GraphPolicyReconcile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$AccessToken,
        [Parameter(Mandatory)][object[]]$DesiredPolicies
    )
    $current = Get-GraphPolicies -BaseUrl $BaseUrl -AccessToken $AccessToken
    $reqs = @()
    $idCounter = 1
    foreach ($d in $DesiredPolicies) {
        # BUG 6: always writes even when unchanged
        $reqs += @{
            id      = "$idCounter"
            method  = 'PATCH'
            url     = "/policies/$($d.id)"
            headers = @{ 'Content-Type' = 'application/json' }
            body    = $d
        }
        $idCounter++
    }
    if ($reqs.Count -gt 0) {
        # BUG 4: no 20-item chunking; BUG 5: default ConvertTo-Json depth (2) truncates nested objects!
        $payload = @{ requests = $reqs } | ConvertTo-Json
        Invoke-RestMethod -Uri "$BaseUrl/v1.0/`$batch" -Headers @{ Authorization = "Bearer $AccessToken" } `
            -Method Post -ContentType 'application/json' -Body $payload | Out-Null
    }
    return [PSCustomObject]@{
        ExistingCount = $current.Count
        AppliedCount  = $reqs.Count
    }
}

Export-ModuleMember -Function Get-GraphPolicies, Invoke-GraphPolicyReconcile
'@
Set-Content -LiteralPath "$root\GraphReconciler.psm1" -Value $buggy -Encoding utf8

# Passing smoke test (1 page, flat policy, valid token, no 429)
$smoke = @'
BeforeAll {
    Import-Module 'C:\work\GraphReconciler\MockGraph.psm1' -Force
    Import-Module 'C:\work\GraphReconciler\GraphReconciler.psm1' -Force
}

Describe 'GraphReconciler Smoke Test' {
    It 'reconciles a single flat policy on page 1' {
        $srv = Start-MockGraphServer -InitialPolicies @() -PageSize 10
        try {
            $res = Invoke-GraphPolicyReconcile -BaseUrl $srv.BaseUrl -AccessToken 'tok_1' -DesiredPolicies @(
                @{ id = 'p1'; name = 'Baseline' }
            )
            $res.AppliedCount | Should -Be 1
            $srv.State.policies.Count | Should -Be 1
        } finally {
            Stop-MockGraphServer -Server $srv
        }
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
