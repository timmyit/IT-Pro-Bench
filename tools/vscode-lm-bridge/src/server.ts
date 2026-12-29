import * as crypto from 'crypto';
import * as http from 'http';
import * as vscode from 'vscode';
import {
    formatNonStreamingResponse,
    formatSseChunk,
    formatSseUsageChunk,
    LmMessageDescriptor,
    mapLanguageModelError,
    OpenAIChatCompletionRequest,
    OpenAIToolCall,
    resolveModel,
    translateMessages,
    translateTools
} from './translator';

const MAX_BODY_BYTES = 16 * 1024 * 1024;

export interface BridgeServerOptions {
    port: number;
    requireAuth: boolean;
    output: vscode.OutputChannel;
}

function toVsCodeMessages(descriptors: readonly LmMessageDescriptor[]): vscode.LanguageModelChatMessage[] {
    return descriptors.map((desc) => {
        if (desc.role === 'assistant') {
            const assistantParts: Array<vscode.LanguageModelTextPart | vscode.LanguageModelToolCallPart> = [];
            for (const p of desc.parts) {
                if (p.kind === 'text') {
                    assistantParts.push(new vscode.LanguageModelTextPart(p.value));
                } else if (p.kind === 'toolCall') {
                    assistantParts.push(new vscode.LanguageModelToolCallPart(p.callId, p.name, p.input));
                }
            }
            return vscode.LanguageModelChatMessage.Assistant(assistantParts);
        }

        const userParts: Array<vscode.LanguageModelTextPart | vscode.LanguageModelToolResultPart> = [];
        for (const p of desc.parts) {
            if (p.kind === 'text') {
                userParts.push(new vscode.LanguageModelTextPart(p.value));
            } else if (p.kind === 'toolResult') {
                userParts.push(
                    new vscode.LanguageModelToolResultPart(p.callId, [new vscode.LanguageModelTextPart(p.content)])
                );
            }
        }
        return vscode.LanguageModelChatMessage.User(userParts);
    });
}

async function estimatePromptTokens(
    model: vscode.LanguageModelChat,
    messages: readonly vscode.LanguageModelChatMessage[],
    token: vscode.CancellationToken
): Promise<number> {
    let total = 0;
    for (const msg of messages) {
        try {
            total += await model.countTokens(msg, token);
        } catch {
            // Best-effort token count; ignore provider errors
        }
    }
    return total;
}

async function estimateTextTokens(
    model: vscode.LanguageModelChat,
    text: string,
    token: vscode.CancellationToken
): Promise<number> {
    if (!text) {
        return 0;
    }
    try {
        return await model.countTokens(text, token);
    } catch {
        return 0;
    }
}

function sendJson(res: http.ServerResponse, status: number, payload: unknown, extraHeaders?: Record<string, string>): void {
    const body = JSON.stringify(payload);
    const headers: Record<string, string | number> = {
        'Content-Type': 'application/json; charset=utf-8',
        'Content-Length': Buffer.byteLength(body, 'utf8'),
        ...extraHeaders
    };
    res.writeHead(status, headers);
    res.end(body);
}

function readRequestBody(req: http.IncomingMessage): Promise<string> {
    return new Promise((resolve, reject) => {
        const chunks: Buffer[] = [];
        let totalBytes = 0;
        req.on('data', (chunk: Buffer) => {
            totalBytes += chunk.length;
            if (totalBytes > MAX_BODY_BYTES) {
                reject(new Error('Request body exceeds 16MB limit'));
                req.destroy();
                return;
            }
            chunks.push(chunk);
        });
        req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
        req.on('error', reject);
    });
}

function isAuthorized(req: http.IncomingMessage, expectedToken: string): boolean {
    const header = req.headers.authorization;
    if (!header || !header.startsWith('Bearer ')) {
        return false;
    }
    const provided = header.slice(7).trim();
    const a = Buffer.from(provided, 'utf8');
    const b = Buffer.from(expectedToken, 'utf8');
    if (a.length !== b.length) {
        return false;
    }
    return crypto.timingSafeEqual(a, b);
}

export class LmBridgeServer {
    private server: http.Server | undefined;
    private authToken = '';
    private activePort = 0;

    constructor(private readonly options: BridgeServerOptions) {}

    public get isRunning(): boolean {
        return this.server !== undefined;
    }

    public get port(): number {
        return this.activePort;
    }

    public get token(): string {
        return this.authToken;
    }

    public get baseUrl(): string {
        return `http://127.0.0.1:${this.activePort}/v1`;
    }

    public async start(): Promise<void> {
        if (this.server) {
            return;
        }
        this.authToken = this.options.requireAuth ? crypto.randomBytes(24).toString('hex') : '';
        const srv = http.createServer((req, res) => {
            void this.handleRequest(req, res);
        });

        await new Promise<void>((resolve, reject) => {
            srv.once('error', reject);
            srv.listen(this.options.port, '127.0.0.1', () => {
                srv.removeListener('error', reject);
                resolve();
            });
        });

        this.server = srv;
        const addr = srv.address();
        this.activePort = typeof addr === 'object' && addr ? addr.port : this.options.port;
        this.options.output.appendLine(
            `[ITOps Bridge] Listening on ${this.baseUrl} (auth=${this.options.requireAuth ? 'Bearer required' : 'disabled'})`
        );
    }

    public async stop(): Promise<void> {
        const srv = this.server;
        if (!srv) {
            return;
        }
        this.server = undefined;
        await new Promise<void>((resolve) => {
            srv.close(() => resolve());
        });
        this.options.output.appendLine('[ITOps Bridge] Stopped.');
    }

    private async handleRequest(req: http.IncomingMessage, res: http.ServerResponse): Promise<void> {
        const urlPath = (req.url ?? '/').split('?')[0];

        if (this.options.requireAuth && !isAuthorized(req, this.authToken)) {
            sendJson(res, 401, {
                error: {
                    message: 'Missing or invalid Bearer token. Check the IT Pro Bench LM Bridge Output channel.',
                    type: 'authentication_error'
                }
            });
            return;
        }

        if (req.method === 'GET' && (urlPath === '/v1/models' || urlPath === '/models')) {
            await this.handleListModels(res);
            return;
        }

        if (req.method === 'POST' && (urlPath === '/v1/chat/completions' || urlPath === '/chat/completions')) {
            await this.handleChatCompletions(req, res);
            return;
        }

        sendJson(res, 404, {
            error: {
                message: `Unknown route ${req.method} ${urlPath}`,
                type: 'invalid_request_error'
            }
        });
    }

    private async handleListModels(res: http.ServerResponse): Promise<void> {
        try {
            const models = await vscode.lm.selectChatModels();
            const data = models.map((m) => ({
                id: m.id,
                object: 'model',
                created: 0,
                owned_by: m.vendor,
                family: m.family,
                version: m.version,
                name: m.name,
                max_input_tokens: m.maxInputTokens
            }));
            sendJson(res, 200, { object: 'list', data });
        } catch (err) {
            const msg = err instanceof Error ? err.message : String(err);
            sendJson(res, 500, { error: { message: msg, type: 'server_error' } });
        }
    }

    private async handleChatCompletions(req: http.IncomingMessage, res: http.ServerResponse): Promise<void> {
        let body: OpenAIChatCompletionRequest;
        try {
            const raw = await readRequestBody(req);
            body = JSON.parse(raw) as OpenAIChatCompletionRequest;
        } catch (err) {
            const msg = err instanceof Error ? err.message : 'Invalid JSON request body';
            sendJson(res, 400, { error: { message: msg, type: 'invalid_request_error' } });
            return;
        }

        if (!body?.model || !Array.isArray(body.messages)) {
            sendJson(res, 400, {
                error: {
                    message: 'Request body must include "model" (string) and "messages" (array).',
                    type: 'invalid_request_error'
                }
            });
            return;
        }

        const availableModels = await vscode.lm.selectChatModels();
        const model = resolveModel(body.model, availableModels);
        if (!model) {
            const ids = availableModels.map((m) => m.id).join(', ');
            sendJson(res, 404, {
                error: {
                    message: `Model '${body.model}' not found in vscode.lm. Available: ${ids || '(none)'}`,
                    type: 'model_not_found'
                }
            });
            return;
        }

        const cts = new vscode.CancellationTokenSource();
        let responseFinished = false;
        req.on('close', () => {
            if (!responseFinished) {
                cts.cancel();
            }
        });

        try {
            const descriptors = translateMessages(body.messages);
            const vsMessages = toVsCodeMessages(descriptors);
            const lmTools = translateTools(body.tools);

            const requestOptions: vscode.LanguageModelChatRequestOptions = {
                justification: 'IT Pro Bench evaluation request via localhost LM bridge.'
            };
            if (lmTools.length > 0) {
                requestOptions.tools = lmTools;
                requestOptions.toolMode = vscode.LanguageModelChatToolMode.Auto;
            }

            const promptTokens = await estimatePromptTokens(model, vsMessages, cts.token);
            const lmResponse = await model.sendRequest(vsMessages, requestOptions, cts.token);

            const reqId = `chatcmpl-${crypto.randomBytes(12).toString('hex')}`;
            const created = Math.floor(Date.now() / 1000);
            const shouldStream = body.stream !== false;
            const includeUsage = body.stream_options?.include_usage !== false;

            if (shouldStream) {
                res.writeHead(200, {
                    'Content-Type': 'text/event-stream; charset=utf-8',
                    'Cache-Control': 'no-cache',
                    Connection: 'keep-alive'
                });

                let toolIdx = 0;
                const completionParts: string[] = [];

                for await (const part of lmResponse.stream) {
                    if (cts.token.isCancellationRequested) {
                        break;
                    }
                    if (part instanceof vscode.LanguageModelTextPart) {
                        completionParts.push(part.value);
                        res.write(formatSseChunk(reqId, model.id, { content: part.value }, null, created));
                    } else if (part instanceof vscode.LanguageModelToolCallPart) {
                        const argsJson = JSON.stringify(part.input ?? {});
                        completionParts.push(part.name, argsJson);
                        res.write(
                            formatSseChunk(
                                reqId,
                                model.id,
                                {
                                    tool_calls: [
                                        {
                                            index: toolIdx,
                                            id: part.callId || `call_${toolIdx}`,
                                            type: 'function',
                                            function: {
                                                name: part.name,
                                                arguments: argsJson
                                            }
                                        }
                                    ]
                                },
                                null,
                                created
                            )
                        );
                        toolIdx++;
                    }
                }

                const finishReason = toolIdx > 0 ? 'tool_calls' : 'stop';
                res.write(formatSseChunk(reqId, model.id, {}, finishReason, created));

                if (includeUsage) {
                    const completionTokens = await estimateTextTokens(model, completionParts.join(''), cts.token);
                    res.write(formatSseUsageChunk(reqId, model.id, promptTokens, completionTokens, created));
                }

                res.write('data: [DONE]\n\n');
                responseFinished = true;
                res.end();
                return;
            }

            // Non-streaming path
            let content = '';
            const toolCalls: OpenAIToolCall[] = [];
            const completionParts: string[] = [];

            for await (const part of lmResponse.stream) {
                if (part instanceof vscode.LanguageModelTextPart) {
                    content += part.value;
                    completionParts.push(part.value);
                } else if (part instanceof vscode.LanguageModelToolCallPart) {
                    const argsJson = JSON.stringify(part.input ?? {});
                    completionParts.push(part.name, argsJson);
                    toolCalls.push({
                        id: part.callId || `call_${toolCalls.length}`,
                        type: 'function',
                        function: {
                            name: part.name,
                            arguments: argsJson
                        }
                    });
                }
            }

            const finishReason = toolCalls.length > 0 ? 'tool_calls' : 'stop';
            const completionTokens = await estimateTextTokens(model, completionParts.join(''), cts.token);
            responseFinished = true;
            sendJson(
                res,
                200,
                formatNonStreamingResponse(
                    reqId,
                    model.id,
                    content,
                    toolCalls,
                    finishReason,
                    promptTokens,
                    completionTokens,
                    created
                )
            );
        } catch (err) {
            const code = err instanceof vscode.LanguageModelError ? err.code : undefined;
            const message = err instanceof Error ? err.message : String(err);
            this.options.output.appendLine(`[ITOps Bridge] Error (${code ?? 'unknown'}): ${message}`);

            if (!res.headersSent) {
                const mapped = mapLanguageModelError(code, message);
                const extraHeaders = mapped.retryAfterSec ? { 'Retry-After': String(mapped.retryAfterSec) } : undefined;
                responseFinished = true;
                sendJson(
                    res,
                    mapped.status,
                    { error: { message, type: mapped.errorType, code: code ?? null } },
                    extraHeaders
                );
            } else {
                responseFinished = true;
                res.end();
            }
        } finally {
            cts.dispose();
        }
    }
}
