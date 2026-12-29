#Requires -Version 7.0
<#
.SYNOPSIS
    Streaming OpenAI-compatible /v1/chat/completions SSE client with TTFT, usage, and tool_call assembly.
#>

Set-StrictMode -Version Latest

function New-ChatCompletionRequestBody {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][object[]]$Messages,
        [object[]]$Tools = @(),
        [Nullable[double]]$Temperature = 0.0,
        [int]$MaxTokens = 4096,
        [switch]$UseMaxCompletionTokens,
        [string]$ReasoningEffort = '',
        [bool]$IncludeUsage = $true
    )

    $body = [ordered]@{
        model    = $Model
        messages = @($Messages)
        stream   = $true
    }

    if ($IncludeUsage) {
        $body['stream_options'] = [ordered]@{ include_usage = $true }
    }
    if ($Tools -and $Tools.Count -gt 0) {
        $body['tools'] = @($Tools)
    }
    if ($null -ne $Temperature) {
        $body['temperature'] = [double]$Temperature
    }
    if ($MaxTokens -gt 0) {
        if ($UseMaxCompletionTokens) {
            $body['max_completion_tokens'] = $MaxTokens
        } else {
            $body['max_tokens'] = $MaxTokens
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ReasoningEffort)) {
        $body['reasoning_effort'] = $ReasoningEffort.Trim()
    }

    return $body
}

function ConvertFrom-SseStreamLines {
    <#
    .SYNOPSIS
        Pure parser for OpenAI-compatible SSE stream lines.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines
    )

    $contentSb = [System.Text.StringBuilder]::new()
    $reasoningSb = [System.Text.StringBuilder]::new()
    $toolCallMap = @{}
    $usage = [ordered]@{
        prompt_tokens     = 0
        completion_tokens = 0
        total_tokens      = 0
        cached_tokens     = 0
    }
    $finishReason = $null
    $firstDeltaLineIndex = -1

    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $raw = $Lines[$i]
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        $trimmed = $raw.Trim()
        if ($trimmed.StartsWith(':')) { continue }
        if (-not $trimmed.StartsWith('data:')) { continue }

        $payload = $trimmed.Substring(5).Trim()
        if ($payload -eq '[DONE]') { break }
        if ([string]::IsNullOrWhiteSpace($payload)) { continue }

        $chunk = $null
        try {
            $chunk = $payload | ConvertFrom-Json -Depth 20
        } catch {
            continue
        }

        if ($chunk.PSObject.Properties['usage'] -and $null -ne $chunk.usage) {
            $u = $chunk.usage
            if ($u.PSObject.Properties['prompt_tokens'] -and $null -ne $u.prompt_tokens) {
                $usage['prompt_tokens'] = [int]$u.prompt_tokens
            }
            if ($u.PSObject.Properties['completion_tokens'] -and $null -ne $u.completion_tokens) {
                $usage['completion_tokens'] = [int]$u.completion_tokens
            }
            if ($u.PSObject.Properties['total_tokens'] -and $null -ne $u.total_tokens) {
                $usage['total_tokens'] = [int]$u.total_tokens
            } else {
                $usage['total_tokens'] = $usage['prompt_tokens'] + $usage['completion_tokens']
            }
            if ($u.PSObject.Properties['prompt_tokens_details'] -and $null -ne $u.prompt_tokens_details) {
                $details = $u.prompt_tokens_details
                if ($details.PSObject.Properties['cached_tokens'] -and $null -ne $details.cached_tokens) {
                    $usage['cached_tokens'] = [int]$details.cached_tokens
                }
            }
        }

        if (-not ($chunk.PSObject.Properties['choices'] -and $chunk.choices -and $chunk.choices.Count -gt 0)) {
            continue
        }

        $choice = $chunk.choices[0]
        if ($choice.PSObject.Properties['finish_reason'] -and -not [string]::IsNullOrEmpty($choice.finish_reason)) {
            $finishReason = [string]$choice.finish_reason
        }

        if (-not ($choice.PSObject.Properties['delta'] -and $null -ne $choice.delta)) {
            continue
        }

        $delta = $choice.delta
        $hadDelta = $false

        if ($delta.PSObject.Properties['content'] -and -not [string]::IsNullOrEmpty($delta.content)) {
            [void]$contentSb.Append([string]$delta.content)
            $hadDelta = $true
        }

        $reasoningVal = $null
        if ($delta.PSObject.Properties['reasoning_content'] -and -not [string]::IsNullOrEmpty($delta.reasoning_content)) {
            $reasoningVal = [string]$delta.reasoning_content
        } elseif ($delta.PSObject.Properties['reasoning'] -and -not [string]::IsNullOrEmpty($delta.reasoning)) {
            $reasoningVal = [string]$delta.reasoning
        }
        if ($null -ne $reasoningVal) {
            [void]$reasoningSb.Append($reasoningVal)
            $hadDelta = $true
        }

        if ($delta.PSObject.Properties['tool_calls'] -and $delta.tool_calls) {
            foreach ($tc in @($delta.tool_calls)) {
                $idx = if ($tc.PSObject.Properties['index'] -and $null -ne $tc.index) { [int]$tc.index } else { 0 }
                if (-not $toolCallMap.ContainsKey($idx)) {
                    $toolCallMap[$idx] = [ordered]@{
                        id       = ''
                        type     = 'function'
                        function = [ordered]@{
                            name      = ''
                            arguments = [System.Text.StringBuilder]::new()
                        }
                    }
                }
                $entry = $toolCallMap[$idx]
                if ($tc.PSObject.Properties['id'] -and -not [string]::IsNullOrEmpty($tc.id)) {
                    $entry['id'] = [string]$tc.id
                }
                if ($tc.PSObject.Properties['type'] -and -not [string]::IsNullOrEmpty($tc.type)) {
                    $entry['type'] = [string]$tc.type
                }
                if ($tc.PSObject.Properties['function'] -and $null -ne $tc.function) {
                    $fn = $tc.function
                    if ($fn.PSObject.Properties['name'] -and -not [string]::IsNullOrEmpty($fn.name)) {
                        $entry['function']['name'] += [string]$fn.name
                        $hadDelta = $true
                    }
                    if ($fn.PSObject.Properties['arguments'] -and $null -ne $fn.arguments -and ([string]$fn.arguments).Length -gt 0) {
                        [void]$entry['function']['arguments'].Append([string]$fn.arguments)
                        $hadDelta = $true
                    }
                }
            }
        }

        if ($hadDelta -and $firstDeltaLineIndex -lt 0) {
            $firstDeltaLineIndex = $i
        }
    }

    $assembledToolCalls = @()
    foreach ($idx in ($toolCallMap.Keys | Sort-Object)) {
        $entry = $toolCallMap[$idx]
        $assembledToolCalls += [ordered]@{
            id       = if ($entry['id']) { $entry['id'] } else { "call_$idx" }
            type     = $entry['type']
            function = [ordered]@{
                name      = $entry['function']['name']
                arguments = $entry['function']['arguments'].ToString()
            }
        }
    }

    return [ordered]@{
        content                = $contentSb.ToString()
        reasoning              = $reasoningSb.ToString()
        tool_calls             = $assembledToolCalls
        usage                  = $usage
        finish_reason          = $finishReason
        first_delta_line_index = $firstDeltaLineIndex
    }
}

function ConvertTo-SafeToolCallsForHistory {
    <#
    .SYNOPSIS
        Clone tool_calls for conversation history, wrapping any malformed function.arguments in valid JSON
        so strict OpenAI-compatible servers (e.g. Radiance) do not reject the next turn with HTTP 400.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$ToolCalls
    )

    $safe = [System.Collections.Generic.List[object]]::new()
    foreach ($tc in $ToolCalls) {
        $rawArgs = if ($tc['function'] -and $null -ne $tc['function']['arguments']) {
            [string]$tc['function']['arguments']
        } else { '' }

        $validJson = $false
        if (-not [string]::IsNullOrWhiteSpace($rawArgs)) {
            try {
                $doc = [System.Text.Json.JsonDocument]::Parse($rawArgs)
                $validJson = ($doc.RootElement.ValueKind -eq [System.Text.Json.JsonValueKind]::Object)
                $doc.Dispose()
            } catch {
                $validJson = $false
            }
        }

        $safeArgs = if ($validJson) {
            $rawArgs
        } else {
            (@{ _malformed_arguments = $rawArgs } | ConvertTo-Json -Compress)
        }

        $safe.Add([ordered]@{
            id       = [string]$tc['id']
            type     = [string]$tc['type']
            function = [ordered]@{
                name      = [string]$tc['function']['name']
                arguments = $safeArgs
            }
        })
    }
    return @($safe)
}

function Get-RetryDelaySeconds {
    <#
    .SYNOPSIS
        Compute retry delay in seconds, honoring HTTP Retry-After (delta-seconds or HTTP-date) when provided.
    #>
    [CmdletBinding()]
    param(
        [int]$Attempt = 1,
        [string]$RetryAfterHeader = '',
        [int]$MaxDelaySec = 120
    )

    if (-not [string]::IsNullOrWhiteSpace($RetryAfterHeader)) {
        $trimmed = $RetryAfterHeader.Trim()
        $parsedNum = 0.0
        if ([double]::TryParse($trimmed, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedNum)) {
            if ($parsedNum -ge 0) {
                return [int][math]::Min($MaxDelaySec, [math]::Max(0, [math]::Ceiling($parsedNum)))
            }
        }
        $parsedDate = [System.DateTimeOffset]::MinValue
        if ([System.DateTimeOffset]::TryParse($trimmed, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedDate)) {
            $delta = ($parsedDate - [System.DateTimeOffset]::UtcNow).TotalSeconds
            return [int][math]::Min($MaxDelaySec, [math]::Max(0, [math]::Ceiling($delta)))
        }
    }

    return [int][math]::Min(30, [math]::Pow(2, [math]::Max(1, $Attempt)))
}

function Invoke-ChatCompletionStream {
    <#
    .SYNOPSIS
        Stream /v1/chat/completions over .NET HttpClient with TTFT, retries, and tool_calls assembly.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][object[]]$Messages,
        [string]$ApiKey = '',
        [object[]]$Tools = @(),
        [Nullable[double]]$Temperature = 0.0,
        [int]$MaxTokens = 4096,
        [switch]$UseMaxCompletionTokens,
        [string]$ReasoningEffort = '',
        [bool]$IncludeUsage = $true,
        [int]$TimeoutSec = 300,
        [int]$MaxRetries = 3
    )

    $endpoint = $BaseUrl.TrimEnd('/') + '/chat/completions'
    $includeUsageFlag = $IncludeUsage

    $handler = [System.Net.Http.HttpClientHandler]::new()
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan

    try {
        for ($attempt = 1; $attempt -le ($MaxRetries + 1); $attempt++) {
            $bodyObj = New-ChatCompletionRequestBody `
                -Model $Model `
                -Messages $Messages `
                -Tools $Tools `
                -Temperature $Temperature `
                -MaxTokens $MaxTokens `
                -UseMaxCompletionTokens:$UseMaxCompletionTokens `
                -ReasoningEffort $ReasoningEffort `
                -IncludeUsage $includeUsageFlag

            $jsonBody = $bodyObj | ConvertTo-Json -Depth 20 -Compress
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $cts = [System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds($TimeoutSec))

            $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $endpoint)
            $request.Content = [System.Net.Http.StringContent]::new($jsonBody, [System.Text.Encoding]::UTF8, 'application/json')
            $request.Headers.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new('text/event-stream'))
            if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
                $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $ApiKey.Trim())
            }

            $response = $null
            try {
                $response = $client.SendAsync(
                    $request,
                    [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead,
                    $cts.Token
                ).GetAwaiter().GetResult()

                $statusCode = [int]$response.StatusCode
                if (-not $response.IsSuccessStatusCode) {
                    $errText = $response.Content.ReadAsStringAsync($cts.Token).GetAwaiter().GetResult()

                    if ($statusCode -eq 400 -and $includeUsageFlag -and $errText -match 'stream_options') {
                        $includeUsageFlag = $false
                        continue
                    }

                    if ($statusCode -in @(429, 502, 503, 504) -and $attempt -le $MaxRetries) {
                        $retryAfterRaw = ''
                        $raValues = $null
                        if ($response.Headers.TryGetValues('Retry-After', [ref]$raValues)) {
                            $retryAfterRaw = @($raValues | Select-Object -First 1) -join ''
                        }
                        $backoff = Get-RetryDelaySeconds -Attempt $attempt -RetryAfterHeader $retryAfterRaw
                        if ($backoff -gt 0) {
                            Start-Sleep -Seconds $backoff
                        }
                        continue
                    }

                    $sw.Stop()
                    return [ordered]@{
                        ok            = $false
                        status        = $statusCode
                        error         = $errText
                        content       = ''
                        reasoning     = ''
                        tool_calls    = @()
                        usage         = [ordered]@{ prompt_tokens = 0; completion_tokens = 0; total_tokens = 0; cached_tokens = 0 }
                        finish_reason = 'error'
                        ttft_s        = $null
                        wall_s        = [math]::Round($sw.Elapsed.TotalSeconds, 3)
                    }
                }

                $stream = $response.Content.ReadAsStreamAsync($cts.Token).GetAwaiter().GetResult()
                $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
                $lines = [System.Collections.Generic.List[string]]::new()
                $lineTimes = [System.Collections.Generic.List[double]]::new()

                try {
                    while ($true) {
                        $line = $reader.ReadLineAsync($cts.Token).GetAwaiter().GetResult()
                        if ($null -eq $line) { break }
                        $elapsedNow = $sw.Elapsed.TotalSeconds
                        $lines.Add($line)
                        $lineTimes.Add($elapsedNow)
                        if ($line.Trim() -eq 'data: [DONE]') { break }
                    }
                } finally {
                    $reader.Dispose()
                    $stream.Dispose()
                }

                $sw.Stop()
                $parsed = ConvertFrom-SseStreamLines -Lines $lines.ToArray()
                $ttft = $null
                if ($parsed['first_delta_line_index'] -ge 0 -and $parsed['first_delta_line_index'] -lt $lineTimes.Count) {
                    $ttft = [math]::Round($lineTimes[$parsed['first_delta_line_index']], 3)
                }

                return [ordered]@{
                    ok            = $true
                    status        = $statusCode
                    error         = $null
                    content       = $parsed['content']
                    reasoning     = $parsed['reasoning']
                    tool_calls    = $parsed['tool_calls']
                    usage         = $parsed['usage']
                    finish_reason = $parsed['finish_reason']
                    ttft_s        = $ttft
                    wall_s        = [math]::Round($sw.Elapsed.TotalSeconds, 3)
                }
            } catch [System.OperationCanceledException] {
                $sw.Stop()
                return [ordered]@{
                    ok            = $false
                    status        = 408
                    error         = "Request timed out after ${TimeoutSec}s"
                    content       = ''
                    reasoning     = ''
                    tool_calls    = @()
                    usage         = [ordered]@{ prompt_tokens = 0; completion_tokens = 0; total_tokens = 0; cached_tokens = 0 }
                    finish_reason = 'timeout'
                    ttft_s        = $null
                    wall_s        = [math]::Round($sw.Elapsed.TotalSeconds, 3)
                }
            } catch {
                if ($attempt -le $MaxRetries) {
                    $backoff = [math]::Min(30, [math]::Pow(2, $attempt))
                    Start-Sleep -Seconds $backoff
                    continue
                }
                $sw.Stop()
                return [ordered]@{
                    ok            = $false
                    status        = 0
                    error         = $_.Exception.Message
                    content       = ''
                    reasoning     = ''
                    tool_calls    = @()
                    usage         = [ordered]@{ prompt_tokens = 0; completion_tokens = 0; total_tokens = 0; cached_tokens = 0 }
                    finish_reason = 'error'
                    ttft_s        = $null
                    wall_s        = [math]::Round($sw.Elapsed.TotalSeconds, 3)
                }
            } finally {
                if ($response) { $response.Dispose() }
                $request.Dispose()
                $cts.Dispose()
            }
        }
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }
}
