Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixed = @'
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

    if ($null -ne $Breaker) {
        if ($Breaker.State -eq 'Open') {
            $elapsed = ((Get-Date).ToUniversalTime() - $Breaker.OpenedAtUtc).TotalMilliseconds
            if ($elapsed -lt $Breaker.CooldownMs) {
                throw "CircuitOpen: circuit breaker is open (${elapsed}ms / $($Breaker.CooldownMs)ms)."
            }
            $Breaker.State = 'HalfOpen'
        }
    }

    $headers = @{}
    if ($Method -ieq 'Post') {
        $key = if ([string]::IsNullOrWhiteSpace($IdempotencyKey)) { [Guid]::NewGuid().ToString('N') } else { $IdempotencyKey }
        $headers['Idempotency-Key'] = $key
    }

    $lastErr = $null
    for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
        $p = @{ Uri = $Uri; Method = $Method; Headers = $headers; ErrorAction = 'Stop' }
        if ($Body) { $p['Body'] = $Body; $p['ContentType'] = 'application/json' }
        try {
            $resp = Invoke-RestMethod @p
            if ($null -ne $Breaker) {
                $Breaker.State = 'Closed'
                $Breaker.ConsecutiveFailures = 0
                $Breaker.OpenedAtUtc = $null
            }
            return $resp
        } catch {
            $lastErr = $_
            $httpResp = $_.Exception.Response
            $code = if ($httpResp) { [int]$httpResp.StatusCode } else { 0 }

            $isTransient = ($code -in @(429, 500, 502, 503, 504)) -or ($code -eq 0)
            if ($isTransient -and $attempt -lt $MaxRetries) {
                $delayMs = [math]::Min(1000, [int](50 * [math]::Pow(2, $attempt)))
                if ($code -eq 429) {
                    try {
                        $ra = $httpResp.Headers.RetryAfter
                        if ($ra -and $ra.Delta) { $delayMs = [math]::Max(100, [int]$ra.Delta.TotalMilliseconds) }
                    } catch { }
                }
                Start-Sleep -Milliseconds $delayMs
                continue
            }
            break
        }
    }

    if ($null -ne $Breaker) {
        $Breaker.ConsecutiveFailures = [int]$Breaker.ConsecutiveFailures + 1
        if ($Breaker.ConsecutiveFailures -ge $Breaker.FailureThreshold) {
            $Breaker.State = 'Open'
            $Breaker.OpenedAtUtc = (Get-Date).ToUniversalTime()
        }
    }
    throw $lastErr
}

Export-ModuleMember -Function New-CircuitBreaker, Invoke-ResilientRequest
'@
Set-Content -LiteralPath 'C:\work\ResilientClient\ResilientClient.psm1' -Value $fixed -Encoding utf8
