Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = 'C:\work\ResilientClient'
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$root\Tests" | Out-Null

$mockApi = @'
Set-StrictMode -Version Latest

function Start-MockResilientApi {
    param(
        [int[]]$StatusSequence = @(200)
    )
    $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $tcp.Start(); $port = $tcp.LocalEndpoint.Port; $tcp.Stop()

    $state = [hashtable]::Synchronized(@{
        seq          = [System.Collections.ArrayList]::new()
        hits         = 0
        post_applied = 0
        seen_keys    = [System.Collections.ArrayList]::new()
        stop         = $false
    })
    foreach ($code in $StatusSequence) { [void]$state.seq.Add([int]$code) }

    $ready = [System.Threading.ManualResetEventSlim]::new($false)
    $job = Start-ThreadJob -ScriptBlock {
        param($Port, $St, $Ev)
        $http = [System.Net.HttpListener]::new()
        $http.Prefixes.Add("http://127.0.0.1:$Port/")
        $http.Start()
        $Ev.Set()
        try {
            while (-not $St.stop) {
                $ar = $http.BeginGetContext($null, $null)
                while (-not $ar.AsyncWaitHandle.WaitOne(100)) { if ($St.stop) { return } }
                $ctx = try { $http.EndGetContext($ar) } catch { break }
                $req = $ctx.Request; $res = $ctx.Response
                $sr = [System.IO.StreamReader]::new($req.InputStream); [void]$sr.ReadToEnd(); $sr.Dispose()

                $idx = [int]$St.hits
                $St.hits = $idx + 1
                $code = if ($idx -lt $St.seq.Count) { [int]$St.seq[$idx] } else { [int]$St.seq[$St.seq.Count - 1] }

                if ($req.HttpMethod -eq 'POST') {
                    $ik = $req.Headers['Idempotency-Key']
                    if ([string]::IsNullOrEmpty($ik) -or -not $St.seen_keys.Contains($ik)) {
                        if (-not [string]::IsNullOrEmpty($ik)) { [void]$St.seen_keys.Add($ik) }
                        $St.post_applied = [int]$St.post_applied + 1
                    }
                }

                $res.StatusCode = $code
                $res.ContentType = 'application/json'
                if ($code -eq 429) { $res.Headers.Add('Retry-After', '1') }
                $bytes = [System.Text.Encoding]::UTF8.GetBytes("{`"status`":$code,`"hit`":$($St.hits)}")
                $res.ContentLength64 = $bytes.Length
                $res.OutputStream.Write($bytes, 0, $bytes.Length)
                $res.Close()
            }
        } finally { $http.Stop(); $http.Close() }
    } -ArgumentList $port, $state, $ready
    $ready.Wait(5000) | Out-Null

    return [PSCustomObject]@{ BaseUrl = "http://127.0.0.1:$port"; State = $state; Job = $job }
}

function Stop-MockResilientApi {
    param([Parameter(Mandatory)]$Server)
    $Server.State.stop = $true
    Wait-Job -Job $Server.Job -Timeout 5 | Out-Null
    Remove-Job -Job $Server.Job -Force -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function Start-MockResilientApi, Stop-MockResilientApi
'@
Set-Content -LiteralPath "$root\MockApi.psm1" -Value $mockApi -Encoding utf8

$buggy = @'
Set-StrictMode -Version Latest

function New-CircuitBreaker {
    param(
        [int]$FailureThreshold = 2,
        [int]$CooldownMs = 500
    )
    return [PSCustomObject]@{
        State               = 'Closed'
        FailureThreshold    = $FailureThreshold
        CooldownMs          = $CooldownMs
        ConsecutiveFailures = 0
        OpenedAtUtc         = $null
    }
}

function Invoke-ResilientRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Uri,
        [string]$Method = 'Get',
        [string]$Body = '',
        [int]$MaxRetries = 2,
        $Breaker = $null,
        [string]$IdempotencyKey = ''
    )

    # BUG 1, 2, 3, 4: no retries, no breaker enforcement, no Idempotency-Key header
    $p = @{ Uri = $Uri; Method = $Method; ErrorAction = 'Stop' }
    if ($Body) { $p['Body'] = $Body; $p['ContentType'] = 'application/json' }
    return (Invoke-RestMethod @p)
}

Export-ModuleMember -Function New-CircuitBreaker, Invoke-ResilientRequest
'@
Set-Content -LiteralPath "$root\ResilientClient.psm1" -Value $buggy -Encoding utf8

$smoke = @'
BeforeAll {
    Import-Module 'C:\work\ResilientClient\MockApi.psm1' -Force
    Import-Module 'C:\work\ResilientClient\ResilientClient.psm1' -Force
}

Describe 'ResilientClient Smoke Test' {
    It 'succeeds on an HTTP 200 GET' {
        $srv = Start-MockResilientApi -StatusSequence @(200)
        try {
            $r = Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/ok"
            $r.status | Should -Be 200
        } finally {
            Stop-MockResilientApi -Server $srv
        }
    }
}
'@
Set-Content -LiteralPath "$root\Tests\Smoke.Tests.ps1" -Value $smoke -Encoding utf8
