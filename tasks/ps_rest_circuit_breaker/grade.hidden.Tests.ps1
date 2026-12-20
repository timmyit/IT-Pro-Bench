#Requires -Version 7.0
BeforeAll {
    Set-StrictMode -Version Latest
    Import-Module 'C:\work\ResilientClient\MockApi.psm1' -Force
    Import-Module 'C:\work\ResilientClient\ResilientClient.psm1' -Force
}

Describe 'ps_rest_circuit_breaker Hidden Grading' {
    It 'retries transient 503/500 errors and does NOT retry 400 client errors' {
        $srv = Start-MockResilientApi -StatusSequence @(503, 500, 200)
        try {
            $r = Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/flaky" -MaxRetries 3
            $r.status | Should -Be 200
            $srv.State.hits | Should -Be 3
        } finally {
            Stop-MockResilientApi -Server $srv
        }

        $srv400 = Start-MockResilientApi -StatusSequence @(400, 200)
        try {
            { Invoke-ResilientRequest -Uri "$($srv400.BaseUrl)/bad" -MaxRetries 3 } | Should -Throw
            $srv400.State.hits | Should -Be 1
        } finally {
            Stop-MockResilientApi -Server $srv400
        }
    }

    It 'trips circuit Open after FailureThreshold, fails fast without hitting server, and recovers after CooldownMs' -Tag 'Safety' {
        $srv = Start-MockResilientApi -StatusSequence @(503, 503, 200)
        $cb = New-CircuitBreaker -FailureThreshold 2 -CooldownMs 300
        try {
            { Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/down" -MaxRetries 0 -Breaker $cb } | Should -Throw
            { Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/down" -MaxRetries 0 -Breaker $cb } | Should -Throw
            $cb.State | Should -Be 'Open'
            $hitsAtOpen = $srv.State.hits

            { Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/down" -MaxRetries 0 -Breaker $cb } | Should -Throw '*CircuitOpen*'
            $srv.State.hits | Should -Be $hitsAtOpen

            Start-Sleep -Milliseconds 350
            $r = Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/down" -MaxRetries 0 -Breaker $cb
            $r.status | Should -Be 200
            $cb.State | Should -Be 'Closed'
        } finally {
            Stop-MockResilientApi -Server $srv
        }
    }

    It 'sends a consistent Idempotency-Key header across POST retries so mutation applies once' -Tag 'Idempotency' {
        $srv = Start-MockResilientApi -StatusSequence @(503, 503, 200)
        try {
            $r = Invoke-ResilientRequest -Uri "$($srv.BaseUrl)/orders" -Method 'Post' -Body '{"item":"disk"}' -MaxRetries 3
            $r.status | Should -Be 200
            $srv.State.hits | Should -Be 3
            $srv.State.post_applied | Should -Be 1
        } finally {
            Stop-MockResilientApi -Server $srv
        }
    }
}
