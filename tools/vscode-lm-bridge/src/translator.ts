export interface OpenAIToolCall {
    id: string;
    type: 'function';
    function: {
        name: string;
        arguments: string;
    };
}

export interface OpenAIContentPart {
    type: string;
    text?: string;
}

export interface OpenAIMessage {
    role: 'system' | 'developer' | 'user' | 'assistant' | 'tool';
    content?: string | OpenAIContentPart[] | null;
    tool_calls?: OpenAIToolCall[];
    tool_call_id?: string;
    name?: string;
}

export interface OpenAIToolDefinition {
    type: string;
    function?: {
        name: string;
        description?: string;
        parameters?: Record<string, unknown>;
    };
}

export interface OpenAIChatCompletionRequest {
    model: string;
    messages: OpenAIMessage[];
    tools?: OpenAIToolDefinition[];
    stream?: boolean;
    stream_options?: {
        include_usage?: boolean;
    };
}

export interface BridgeModelInfo {
    id: string;
    vendor: string;
    family: string;
    version: string;
    name: string;
    maxInputTokens: number;
}

export type LmMessagePart =
    | { kind: 'text'; value: string }
    | { kind: 'toolCall'; callId: string; name: string; input: Record<string, unknown> }
    | { kind: 'toolResult'; callId: string; content: string };

export interface LmMessageDescriptor {
    role: 'user' | 'assistant';
    parts: LmMessagePart[];
}

export interface LmToolDescriptor {
    name: string;
    description: string;
    inputSchema: Record<string, unknown>;
}

export function resolveModel<T extends BridgeModelInfo>(requestedModel: string, models: readonly T[]): T | undefined {
    const target = requestedModel.trim().toLowerCase();
    if (!target) {
        return undefined;
    }

    return (
        models.find((m) => m.id.toLowerCase() === target) ??
        models.find((m) => `${m.vendor}/${m.id}`.toLowerCase() === target) ??
        models.find((m) => m.family.toLowerCase() === target) ??
        models.find((m) => `${m.vendor}/${m.family}`.toLowerCase() === target)
    );
}

export function extractTextContent(content: OpenAIMessage['content']): string {
    if (typeof content === 'string') {
        return content;
    }
    if (Array.isArray(content)) {
        return content
            .filter((p) => p && typeof p === 'object' && typeof p.text === 'string')
            .map((p) => p.text as string)
            .join('');
    }
    return '';
}

export function parseToolArguments(raw: string | undefined): Record<string, unknown> {
    if (!raw || !raw.trim()) {
        return {};
    }
    try {
        const parsed: unknown = JSON.parse(raw);
        if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
            return parsed as Record<string, unknown>;
        }
        return { _value: parsed };
    } catch {
        return { _malformed_arguments: raw };
    }
}

export function translateMessages(messages: readonly OpenAIMessage[]): LmMessageDescriptor[] {
    const out: LmMessageDescriptor[] = [];

    for (const msg of messages) {
        if (msg.role === 'system' || msg.role === 'developer' || msg.role === 'user') {
            const text = extractTextContent(msg.content);
            out.push({
                role: 'user',
                parts: [{ kind: 'text', value: text }]
            });
            continue;
        }

        if (msg.role === 'assistant') {
            const parts: LmMessagePart[] = [];
            const text = extractTextContent(msg.content);
            if (text.length > 0) {
                parts.push({ kind: 'text', value: text });
            }
            if (Array.isArray(msg.tool_calls)) {
                for (let i = 0; i < msg.tool_calls.length; i++) {
                    const tc = msg.tool_calls[i];
                    if (!tc?.function?.name) {
                        continue;
                    }
                    parts.push({
                        kind: 'toolCall',
                        callId: tc.id || `call_${i}`,
                        name: tc.function.name,
                        input: parseToolArguments(tc.function.arguments)
                    });
                }
            }
            if (parts.length === 0) {
                parts.push({ kind: 'text', value: '' });
            }
            out.push({ role: 'assistant', parts });
            continue;
        }

        if (msg.role === 'tool') {
            const part: LmMessagePart = {
                kind: 'toolResult',
                callId: msg.tool_call_id || 'call_0',
                content: extractTextContent(msg.content)
            };
            const prev = out[out.length - 1];
            if (prev && prev.role === 'user' && prev.parts.every((p) => p.kind === 'toolResult')) {
                prev.parts.push(part);
            } else {
                out.push({ role: 'user', parts: [part] });
            }
        }
    }

    return out;
}

export function translateTools(tools?: readonly OpenAIToolDefinition[]): LmToolDescriptor[] {
    if (!Array.isArray(tools) || tools.length === 0) {
        return [];
    }
    const result: LmToolDescriptor[] = [];
    for (const tool of tools) {
        if (tool?.type !== 'function' || !tool.function?.name) {
            continue;
        }
        result.push({
            name: tool.function.name,
            description: tool.function.description ?? '',
            inputSchema: tool.function.parameters ?? { type: 'object', properties: {} }
        });
    }
    return result;
}

export function formatSseChunk(
    id: string,
    model: string,
    delta: Record<string, unknown>,
    finishReason: string | null = null,
    created: number = Math.floor(Date.now() / 1000)
): string {
    const payload = {
        id,
        object: 'chat.completion.chunk',
        created,
        model,
        choices: [
            {
                index: 0,
                delta,
                finish_reason: finishReason
            }
        ]
    };
    return `data: ${JSON.stringify(payload)}\n\n`;
}

export function formatSseUsageChunk(
    id: string,
    model: string,
    promptTokens: number,
    completionTokens: number,
    created: number = Math.floor(Date.now() / 1000)
): string {
    const payload = {
        id,
        object: 'chat.completion.chunk',
        created,
        model,
        choices: [],
        usage: {
            prompt_tokens: promptTokens,
            completion_tokens: completionTokens,
            total_tokens: promptTokens + completionTokens,
            prompt_tokens_details: {
                cached_tokens: 0
            }
        }
    };
    return `data: ${JSON.stringify(payload)}\n\n`;
}

export function formatNonStreamingResponse(
    id: string,
    model: string,
    content: string,
    toolCalls: readonly OpenAIToolCall[],
    finishReason: string,
    promptTokens: number,
    completionTokens: number,
    created: number = Math.floor(Date.now() / 1000)
): Record<string, unknown> {
    const message: Record<string, unknown> = {
        role: 'assistant',
        content
    };
    if (toolCalls.length > 0) {
        message.tool_calls = toolCalls;
    }
    return {
        id,
        object: 'chat.completion',
        created,
        model,
        choices: [
            {
                index: 0,
                message,
                finish_reason: finishReason
            }
        ],
        usage: {
            prompt_tokens: promptTokens,
            completion_tokens: completionTokens,
            total_tokens: promptTokens + completionTokens,
            prompt_tokens_details: {
                cached_tokens: 0
            }
        }
    };
}

export function mapLanguageModelError(
    code: string | undefined,
    message: string
): { status: number; retryAfterSec?: number; errorType: string } {
    const lowerCode = (code ?? '').toLowerCase();
    const lowerMsg = message.toLowerCase();

    if (lowerCode === 'nopermissions') {
        return { status: 403, errorType: 'permission_denied' };
    }
    if (lowerCode === 'notfound') {
        return { status: 404, errorType: 'model_not_found' };
    }
    if (
        lowerMsg.includes('rate limit') ||
        lowerMsg.includes('too many requests') ||
        lowerMsg.includes('quota') ||
        lowerMsg.includes('429')
    ) {
        return { status: 429, retryAfterSec: 15, errorType: 'rate_limit_exceeded' };
    }
    if (lowerCode === 'blocked') {
        return { status: 400, errorType: 'content_blocked' };
    }
    return { status: 500, errorType: 'server_error' };
}
