import test from 'node:test';
import assert from 'node:assert/strict';
import {
    BridgeModelInfo,
    formatNonStreamingResponse,
    formatSseChunk,
    formatSseUsageChunk,
    mapLanguageModelError,
    parseToolArguments,
    resolveModel,
    translateMessages,
    translateTools
} from '../src/translator';

const sampleModels: BridgeModelInfo[] = [
    {
        id: 'claude-sonnet-4.5',
        vendor: 'copilot',
        family: 'claude-sonnet-4.5',
        version: '2025-09-29',
        name: 'Claude Sonnet 4.5',
        maxInputTokens: 128000
    },
    {
        id: 'gpt-5',
        vendor: 'copilot',
        family: 'gpt-5',
        version: '2025-08-07',
        name: 'GPT-5',
        maxInputTokens: 128000
    }
];

test('resolveModel matches by id, vendor/id, and family case-insensitively', () => {
    assert.equal(resolveModel('gpt-5', sampleModels)?.id, 'gpt-5');
    assert.equal(resolveModel('copilot/claude-sonnet-4.5', sampleModels)?.id, 'claude-sonnet-4.5');
    assert.equal(resolveModel('CLAUDE-SONNET-4.5', sampleModels)?.id, 'claude-sonnet-4.5');
    assert.equal(resolveModel('nonexistent', sampleModels), undefined);
});

test('translateMessages preserves system prompt, assistant tool_calls, and coalesces consecutive tool results', () => {
    const translated = translateMessages([
        { role: 'system', content: 'You are a Windows engineer.' },
        { role: 'user', content: 'Fix the service.' },
        {
            role: 'assistant',
            content: 'Inspecting now.',
            tool_calls: [
                { id: 'c1', type: 'function', function: { name: 'pwsh', arguments: '{"command":"Get-Service"}' } },
                { id: 'c2', type: 'function', function: { name: 'pwsh', arguments: '{"command":"Get-Process"}' } }
            ]
        },
        { role: 'tool', tool_call_id: 'c1', content: 'exit_code: 0\nStopped' },
        { role: 'tool', tool_call_id: 'c2', content: 'exit_code: 0\nsvchost' }
    ]);

    assert.equal(translated.length, 4);
    assert.deepEqual(translated[0], {
        role: 'user',
        parts: [{ kind: 'text', value: 'You are a Windows engineer.' }]
    });
    assert.equal(translated[2].role, 'assistant');
    assert.equal(translated[2].parts.length, 3);
    assert.deepEqual(translated[2].parts[1], {
        kind: 'toolCall',
        callId: 'c1',
        name: 'pwsh',
        input: { command: 'Get-Service' }
    });
    // Consecutive tool messages are coalesced into one user turn
    assert.equal(translated[3].role, 'user');
    assert.equal(translated[3].parts.length, 2);
    assert.deepEqual(translated[3].parts[0], {
        kind: 'toolResult',
        callId: 'c1',
        content: 'exit_code: 0\nStopped'
    });
    assert.deepEqual(translated[3].parts[1], {
        kind: 'toolResult',
        callId: 'c2',
        content: 'exit_code: 0\nsvchost'
    });
});

test('parseToolArguments handles valid JSON, empty strings, and malformed JSON safely', () => {
    assert.deepEqual(parseToolArguments('{"command":"Get-Date"}'), { command: 'Get-Date' });
    assert.deepEqual(parseToolArguments(''), {});
    assert.deepEqual(parseToolArguments('{"command":"broken'), { _malformed_arguments: '{"command":"broken' });
});

test('translateTools converts OpenAI function tool schema to vscode.lm tool schema', () => {
    const tools = translateTools([
        {
            type: 'function',
            function: {
                name: 'pwsh',
                description: 'Run PowerShell 7',
                parameters: {
                    type: 'object',
                    properties: { command: { type: 'string' } },
                    required: ['command']
                }
            }
        }
    ]);

    assert.equal(tools.length, 1);
    assert.equal(tools[0].name, 'pwsh');
    assert.equal(tools[0].description, 'Run PowerShell 7');
    assert.deepEqual(tools[0].inputSchema, {
        type: 'object',
        properties: { command: { type: 'string' } },
        required: ['command']
    });
});

test('formatSseChunk, formatSseUsageChunk, and formatNonStreamingResponse emit OpenAI-compatible payloads', () => {
    const chunk = formatSseChunk('chatcmpl-1', 'gpt-5', { content: 'hi' }, null, 1700000000);
    assert.ok(chunk.startsWith('data: '));
    assert.ok(chunk.endsWith('\n\n'));
    const parsed = JSON.parse(chunk.slice(6).trim());
    assert.equal(parsed.choices[0].delta.content, 'hi');
    assert.equal(parsed.choices[0].finish_reason, null);

    const usageChunk = formatSseUsageChunk('chatcmpl-1', 'gpt-5', 100, 25, 1700000000);
    const parsedUsage = JSON.parse(usageChunk.slice(6).trim());
    assert.equal(parsedUsage.usage.prompt_tokens, 100);
    assert.equal(parsedUsage.usage.completion_tokens, 25);
    assert.equal(parsedUsage.usage.total_tokens, 125);
    assert.equal(parsedUsage.usage.prompt_tokens_details.cached_tokens, 0);

    const nonStream = formatNonStreamingResponse('chatcmpl-1', 'gpt-5', 'OK', [], 'stop', 10, 2, 1700000000);
    assert.equal((nonStream.choices as Array<{ finish_reason: string }>)[0].finish_reason, 'stop');
});

test('mapLanguageModelError maps VS Code LM error codes and rate limits to HTTP statuses', () => {
    assert.equal(mapLanguageModelError('NoPermissions', 'denied').status, 403);
    assert.equal(mapLanguageModelError('NotFound', 'missing').status, 404);
    assert.equal(mapLanguageModelError('Blocked', 'policy').status, 400);
    const rl = mapLanguageModelError(undefined, 'Rate limit exceeded (429)');
    assert.equal(rl.status, 429);
    assert.equal(rl.retryAfterSec, 15);
    assert.equal(mapLanguageModelError(undefined, 'unexpected').status, 500);
});
