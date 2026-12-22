#Requires -Version 7.0
BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\OpenAIClient.ps1')
}

Describe 'OpenAIClient SSE Parser & Request Builder' {
    It 'parses content and reasoning_content deltas and marks first delta index' {
        $lines = @(
            ': keepalive'
            ''
            'data: {"choices":[{"index":0,"delta":{"role":"assistant"}}]}'
            'data: {"choices":[{"index":0,"delta":{"reasoning_content":"Thinking "}}]}'
            'data: {"choices":[{"index":0,"delta":{"reasoning_content":"step 2."}}]}'
            'data: {"choices":[{"index":0,"delta":{"content":"Hello "}}]}'
            'data: {"choices":[{"index":0,"delta":{"content":"world!"},"finish_reason":"stop"}]}'
            'data: [DONE]'
        )
        $res = ConvertFrom-SseStreamLines -Lines $lines
        $res.reasoning | Should -Be 'Thinking step 2.'
        $res.content | Should -Be 'Hello world!'
        $res.finish_reason | Should -Be 'stop'
        $res.first_delta_line_index | Should -Be 3
    }

    It 'assembles multi-chunk tool_calls across SSE frames in sorted index order' {
        $lines = @(
            'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"pwsh","arguments":"{\"command\":"}}]}}]}'
            'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"pwsh","arguments":"{\"command\":\"Get-"}}]}}]}'
            'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"Service\"}"}}]}}]}'
            'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"\"Get-Process\"}"}}]}}]}'
            'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}'
            'data: [DONE]'
        )
        $res = ConvertFrom-SseStreamLines -Lines $lines
        $res.tool_calls.Count | Should -Be 2
        $res.tool_calls[0].id | Should -Be 'call_a'
        $res.tool_calls[0].function.name | Should -Be 'pwsh'
        $res.tool_calls[0].function.arguments | Should -Be '{"command":"Get-Service"}'
        $res.tool_calls[1].id | Should -Be 'call_b'
        $res.tool_calls[1].function.arguments | Should -Be '{"command":"Get-Process"}'
        $res.finish_reason | Should -Be 'tool_calls'
    }

    It 'extracts usage and prompt_tokens_details.cached_tokens from final frame' {
        $lines = @(
            'data: {"choices":[{"index":0,"delta":{"content":"ok"},"finish_reason":"stop"}]}'
            'data: {"choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":345,"total_tokens":1545,"prompt_tokens_details":{"cached_tokens":900}}}'
            'data: [DONE]'
        )
        $res = ConvertFrom-SseStreamLines -Lines $lines
        $res.usage.prompt_tokens | Should -Be 1200
        $res.usage.completion_tokens | Should -Be 345
        $res.usage.total_tokens | Should -Be 1545
        $res.usage.cached_tokens | Should -Be 900
    }

    It 'includes reasoning_effort only when non-empty and supports max_completion_tokens' {
        $msgs = @(@{ role = 'user'; content = 'hi' })

        $b1 = New-ChatCompletionRequestBody -Model 'm1' -Messages $msgs -ReasoningEffort ''
        $b1.Contains('reasoning_effort') | Should -BeFalse
        $b1.Contains('max_tokens') | Should -BeTrue
        $b1.Contains('max_completion_tokens') | Should -BeFalse

        $b2 = New-ChatCompletionRequestBody -Model 'm2' -Messages $msgs -ReasoningEffort 'medium' -UseMaxCompletionTokens -Temperature $null -IncludeUsage:$false
        $b2['reasoning_effort'] | Should -Be 'medium'
        $b2.Contains('max_completion_tokens') | Should -BeTrue
        $b2.Contains('max_tokens') | Should -BeFalse
        $b2.Contains('temperature') | Should -BeFalse
        $b2.Contains('stream_options') | Should -BeFalse
    }

    It 'sanitizes malformed tool_calls arguments for message history without mutating originals' {
        $orig = @(
            [ordered]@{ id = 'c1'; type = 'function'; function = [ordered]@{ name = 'pwsh'; arguments = '{"command":"Get-Date"}' } }
            [ordered]@{ id = 'c2'; type = 'function'; function = [ordered]@{ name = 'pwsh'; arguments = '{"command":"C:\broken\path' } }
            [ordered]@{ id = 'c3'; type = 'function'; function = [ordered]@{ name = 'pwsh'; arguments = '' } }
        )

        $safe = @(ConvertTo-SafeToolCallsForHistory -ToolCalls $orig)
        $safe.Count | Should -Be 3
        $safe[0].function.arguments | Should -Be '{"command":"Get-Date"}'
        { [System.Text.Json.JsonDocument]::Parse($safe[1].function.arguments).Dispose() } | Should -Not -Throw
        { [System.Text.Json.JsonDocument]::Parse($safe[2].function.arguments).Dispose() } | Should -Not -Throw
        $orig[1].function.arguments | Should -Be '{"command":"C:\broken\path'
    }

    It 'returns ok=$false and finish_reason=error on HTTP 500 from a local listener' {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $port = $listener.LocalEndpoint.Port
        $listener.Stop()

        $ready = [System.Threading.ManualResetEventSlim]::new($false)
        $job = Start-ThreadJob -ScriptBlock {
            param($p, $ev)
            $http = [System.Net.HttpListener]::new()
            $http.Prefixes.Add("http://127.0.0.1:$p/")
            $http.Start()
            $ev.Set()
            try {
                $ctx = $http.GetContext()
                $sr = [System.IO.StreamReader]::new($ctx.Request.InputStream)
                [void]$sr.ReadToEnd()
                $sr.Dispose()
                $ctx.Response.StatusCode = 500
                $ctx.Response.ContentType = 'application/json'
                $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"error":"boom"}')
                $ctx.Response.ContentLength64 = $bytes.Length
                $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $ctx.Response.Close()
            } finally {
                $http.Stop()
            }
        } -ArgumentList $port, $ready
        $ready.Wait(5000) | Out-Null

        try {
            $res = Invoke-ChatCompletionStream -BaseUrl "http://127.0.0.1:$port/v1" -Model 'test' `
                -Messages @(@{ role = 'user'; content = 'hi' }) -MaxRetries 0 -TimeoutSec 10
            $res.ok | Should -BeFalse
            $res.status | Should -Be 500
            $res.finish_reason | Should -Be 'error'
        } finally {
            Wait-Job $job -Timeout 5 | Out-Null
            Remove-Job $job -Force -ErrorAction SilentlyContinue
        }
    }
}
