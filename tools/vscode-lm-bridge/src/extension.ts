import * as vscode from 'vscode';
import { LmBridgeServer } from './server';

let bridge: LmBridgeServer | undefined;
let statusBarItem: vscode.StatusBarItem | undefined;
let outputChannel: vscode.OutputChannel | undefined;

function updateStatusBar(): void {
    if (!statusBarItem) {
        return;
    }
    if (bridge?.isRunning) {
        statusBarItem.text = `$(radio-tower) ITOps Bridge :${bridge.port}`;
        statusBarItem.tooltip = `IT Pro Bench LM Bridge running at ${bridge.baseUrl} (click to stop)`;
        statusBarItem.command = 'itopsBench.stopBridge';
    } else {
        statusBarItem.text = '$(circle-slash) ITOps Bridge';
        statusBarItem.tooltip = 'IT Pro Bench LM Bridge stopped (click to start)';
        statusBarItem.command = 'itopsBench.startBridge';
    }
    statusBarItem.show();
}

function buildRunCommand(modelId: string, baseUrl: string, token: string): string {
    const safeArm = modelId.replace(/[^a-zA-Z0-9]+/g, '_').replace(/^_|_$/g, '').toLowerCase();
    const keyArg = token ? ` -ApiKey "${token}"` : '';
    return `.\\Invoke-ITOpsEval.ps1 -Arm ${safeArm} -BaseUrl ${baseUrl} -Model ${modelId}${keyArg} -UseModelDefaults -Resume -CooldownSec 2`;
}

async function startBridge(): Promise<void> {
    if (bridge?.isRunning) {
        vscode.window.showInformationMessage(`IT Pro Bench LM Bridge is already running at ${bridge.baseUrl}.`);
        return;
    }

    const cfg = vscode.workspace.getConfiguration('itopsBench.bridge');
    const port = cfg.get<number>('port', 11439);
    const requireAuth = cfg.get<boolean>('requireAuth', true);
    if (!outputChannel) {
        outputChannel = vscode.window.createOutputChannel('IT Pro Bench LM Bridge');
    }

    bridge = new LmBridgeServer({ port, requireAuth, output: outputChannel });
    try {
        await bridge.start();
        updateStatusBar();
        outputChannel.show(true);
        if (bridge.token) {
            outputChannel.appendLine(`[ITOps Bridge] Bearer token: ${bridge.token}`);
        }
        outputChannel.appendLine(
            `[ITOps Bridge] Example: ${buildRunCommand('<model-id>', bridge.baseUrl, bridge.token)}`
        );
        vscode.window.showInformationMessage(`IT Pro Bench LM Bridge started at ${bridge.baseUrl}.`);
    } catch (err) {
        bridge = undefined;
        updateStatusBar();
        const msg = err instanceof Error ? err.message : String(err);
        vscode.window.showErrorMessage(`Failed to start IT Pro Bench LM Bridge: ${msg}`);
    }
}

async function stopBridge(): Promise<void> {
    if (!bridge?.isRunning) {
        vscode.window.showInformationMessage('IT Pro Bench LM Bridge is not running.');
        return;
    }
    await bridge.stop();
    bridge = undefined;
    updateStatusBar();
    vscode.window.showInformationMessage('IT Pro Bench LM Bridge stopped.');
}

async function listModels(): Promise<void> {
    if (!outputChannel) {
        outputChannel = vscode.window.createOutputChannel('IT Pro Bench LM Bridge');
    }
    const models = await vscode.lm.selectChatModels();
    outputChannel.show(true);
    outputChannel.appendLine(`[ITOps Bridge] Found ${models.length} available vscode.lm model(s):`);
    for (const m of models) {
        outputChannel.appendLine(
            `  - id=${m.id} | vendor=${m.vendor} | family=${m.family} | version=${m.version} | maxInputTokens=${m.maxInputTokens}`
        );
    }
}

async function copyRunCommand(): Promise<void> {
    if (!bridge?.isRunning) {
        await startBridge();
        if (!bridge?.isRunning) {
            return;
        }
    }
    const models = await vscode.lm.selectChatModels();
    if (models.length === 0) {
        vscode.window.showWarningMessage('No vscode.lm chat models are currently available.');
        return;
    }
    const picked = await vscode.window.showQuickPick(
        models.map((m) => ({
            label: m.id,
            description: `${m.vendor} / ${m.family}`,
            detail: `${m.name} (maxInputTokens=${m.maxInputTokens})`,
            modelId: m.id
        })),
        { placeHolder: 'Select a model to generate a ready-to-run Invoke-ITOpsEval.ps1 command' }
    );
    if (!picked) {
        return;
    }
    const cmd = buildRunCommand(picked.modelId, bridge.baseUrl, bridge.token);
    await vscode.env.clipboard.writeText(cmd);
    vscode.window.showInformationMessage(`Copied Invoke-ITOpsEval.ps1 command for ${picked.modelId} to clipboard.`);
}

export function activate(context: vscode.ExtensionContext): void {
    outputChannel = vscode.window.createOutputChannel('IT Pro Bench LM Bridge');
    statusBarItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
    updateStatusBar();

    context.subscriptions.push(
        outputChannel,
        statusBarItem,
        vscode.commands.registerCommand('itopsBench.startBridge', startBridge),
        vscode.commands.registerCommand('itopsBench.stopBridge', stopBridge),
        vscode.commands.registerCommand('itopsBench.listModels', listModels),
        vscode.commands.registerCommand('itopsBench.copyRunCommand', copyRunCommand)
    );

    const cfg = vscode.workspace.getConfiguration('itopsBench.bridge');
    if (cfg.get<boolean>('autoStart', false)) {
        void startBridge();
    }
}

export async function deactivate(): Promise<void> {
    if (bridge?.isRunning) {
        await bridge.stop();
    }
}
