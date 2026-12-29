# IT Pro Bench LM Bridge (`vscode.lm`)

A lightweight, localhost-only (`127.0.0.1`) VS Code extension that exposes an OpenAI-compatible `/v1/chat/completions` and `/v1/models` HTTP server backed by VS Code's official `vscode.lm` API.

This allows `Invoke-ITOpsEval.ps1` to benchmark cloud models available in VS Code / GitHub Copilot (Claude, GPT, Gemini, BYOK) using the **exact same ITOps-36 system prompts, single `pwsh` tool, VM lifecycle, and hidden Pester grading** as local inference servers.

## Build & Launch

1. Install dev dependencies and compile:

```powershell
Set-Location .\tools\vscode-lm-bridge; npm install; npm run compile
```

2. Run in VS Code:
   - **Extension Development Host**: Open `tools/vscode-lm-bridge` in VS Code and press `F5`, or
   - **Package & install locally**: Run `npx @vscode/vsce package` in `tools/vscode-lm-bridge` and install the resulting `.vsix` via `code --install-extension itops-bench-lm-bridge-0.1.0.vsix`.

## Usage

1. In VS Code, run **IT Pro Bench: Start LM Bridge** from the Command Palette (or click `ITOps Bridge` in the status bar).
2. Run **IT Pro Bench: List Available LM Models** to view exact `id` values exposed by `vscode.lm`, or **IT Pro Bench: Copy Benchmark Command** to pick a model and copy a ready-to-run single-line command.
3. Run the benchmark from the repository root:

```powershell
.\Invoke-ITOpsEval.ps1 -Arm claude_sonnet_4_5 -BaseUrl http://127.0.0.1:11439/v1 -Model claude-sonnet-4.5 -ApiKey "<bearer-token-from-output>" -UseModelDefaults -Resume -CooldownSec 2
```

4. Compare against local runs as usual:

```powershell
.\Compare-Results.ps1
```

## Configuration

| Setting | Default | Description |
|---|---|---|
| `itopsBench.bridge.port` | `11439` | Localhost TCP port (`127.0.0.1`) for the bridge server. |
| `itopsBench.bridge.requireAuth` | `true` | Require a per-session random Bearer token (printed in the **IT Pro Bench LM Bridge** Output channel). |
| `itopsBench.bridge.autoStart` | `false` | Automatically start the bridge when VS Code opens. |

## Known `vscode.lm` Caveats

- **First-run consent**: VS Code prompts once for permission the first time the extension calls `model.sendRequest()` on a Copilot model.
- **Estimated token counts**: `vscode.lm` does not expose server-billed usage; `prompt_tokens` and `completion_tokens` are client-estimated via `model.countTokens()` (`cached_tokens` is reported as `0`).
- **Model-managed sampling/reasoning**: `vscode.lm` does not expose `temperature`, `max_tokens`, or `reasoning_effort`. Pass `-UseModelDefaults` so `Compare-Results.ps1` records `reasoning_effort = default` accurately.
- **Rate limits & quotas**: GitHub Copilot applies per-user rate limits and premium request quotas. Use `-Resume` and `-CooldownSec` (and `Invoke-ITOpsEval.ps1`'s automatic `Retry-After` handling on HTTP 429) for full 36-task runs.

## Tests

```powershell
Set-Location .\tools\vscode-lm-bridge; npm test
```
