# IT Pro Bench (`local-itops-eval`)

A reproducible, air-gapped, objectively graded PowerShell & Windows IT-Operations benchmark suite running natively on a Windows Hyper-V host. Compare any OpenAI-compatible local inference stack (`llama.cpp`, vLLM, SGLang, TensorFold, Radiance, proxies) against frontier cloud models across **ITOps-36** (3 tracks × 12 tasks: **4 Easy / 4 Medium / 4 Hard**):

1. **Single-Shot PowerShell (`singleshot_ps`)** — 12 algorithmic & Windows domain logic tasks without tools (CIDR/VLSM, NTFS effective ACLs, GPO precedence, SDDL parsing, WAL replay, SemVer, registry policy merging, cron, firewall evaluation).
2. **Agentic Multi-File PowerShell (`agentic_ps`)** — 12 multi-file enterprise PowerShell repositories covering real-world pitfalls (encoding, `-WhatIf`, idempotency, non-terminating errors, Graph API pagination/retry, AD lifecycle sync, secret redaction, event log correlation).
3. **Agentic Live Windows Troubleshooting (`agentic_ops`)** — 12 live OS repair scenarios (broken services, firewall/port conflicts, Scheduled Tasks + NTFS ACLs, Schannel TLS/HTTPS bindings, certificate private-key ACL chains, IFEO/ownership recovery, boot persistence forensics, WMI subscriptions, DNS/hosts), verified **after a full VM reboot**.

## Architecture

- **Pure PowerShell 7.4+ host harness** (`Invoke-ITOpsEval.ps1`) streaming `/v1/chat/completions` via .NET `HttpClient` (TTFT, `reasoning_content`, incremental `tool_calls`, `usage`/`cached_tokens`, `finish_reason`, automatic model warmup, and live progress/ETA).
- **Offline DISM Golden Image Builder** (`vm/Build-GoldenImage.ps1`): applies a Windows Eval ISO directly to a GPT/UEFI VHDX, injects tokenized `unattend.xml`, settles OOBE/CBS, installs PowerShell 7 + Pester 5 + PSScriptAnalyzer, disables background OS noise, and seals a read-only `.vhdx` + `.json` manifest.
- **Air-Gapped PowerShell Direct (VMBus) Execution** (`src/VmDriver.ps1`): zero guest NICs, stateless child `pwsh -NoProfile -NonInteractive` calls with hard timeouts and process-tree cleanup, supporting both fast **Standard Checkpoint** resets (~3–6s + UTC clock sync) and cold-boot **Differencing VHDX** resets.
- **Hidden Post-Run Grading**: Pester 5 suites (`grade.hidden.Tests.ps1`) and `PSScriptAnalyzer` checks are injected into `C:\eval_hidden` only after the model stops (and after reboot for `agentic_ops`), with automatic `Safety` and `Idempotency` tag gates.

## Prerequisites

- Windows 10/11 Pro/Enterprise or Windows Server with **Hyper-V** enabled
- **PowerShell 7.4+** (`pwsh`)
- Official Windows Server 2025 or Windows 11 Eval ISO placed in `sources/iso/` (subject to Microsoft's 180-day evaluation license; refresh anytime with `vm/Build-GoldenImage.ps1 -Rebuild`)
- Optional per-machine VM overrides (vCPU, RAM, switch name, default golden image) in `config/settings.local.json` (gitignored; overrides `config/settings.json`)

## Quick Start

```powershell
# 1. Build the read-only golden VHDX + air-gapped checkpoint VM (run elevated once per ISO)
#    Uses the built-in disposable lab password from config/settings.json (override via $env:ITOPSEVAL_GUEST_PASSWORD if desired)
.\vm\Build-GoldenImage.ps1 -IsoPath .\sources\iso\WinServer2025Eval.iso -InitializeCheckpointVm

# 2. Run host-only unit tests (no VM required)
Invoke-Pester ./tests -ExcludeTag HyperV -Output Detailed

# 3. Run Hyper-V driver integration smoke tests
Invoke-Pester ./tests/VmDriver.Integration.Tests.ps1 -Output Detailed

# 4. Validate all tasks (starters fail hidden tests; oracles pass 100% including reboot)
.\Invoke-ITOpsEval.ps1 -SelfCheck -VerifyOracle

# 5. Run a full ITOps-36 benchmark arm (or use -UseModelDefaults / -Domain / -Difficulty / -SkipReboot / -Resume / -CooldownSec)
.\Invoke-ITOpsEval.ps1 -Arm local_model_low -BaseUrl http://localhost:8084/v1 -Model my-model-id -ReasoningEffort low -MaxTokens 16384

# 6. Render side-by-side Markdown comparison tables (add -PerTask for per-task timing and token breakdown)
.\Compare-Results.ps1
```

## Benchmarking Cloud Models via VS Code / GitHub Copilot

To evaluate cloud models available in VS Code / GitHub Copilot (Claude, GPT, Gemini, BYOK) under the exact same ITOps-36 system prompts, single `pwsh` tool, and Hyper-V grading harness, use the included localhost bridge extension in [`tools/vscode-lm-bridge/`](./tools/vscode-lm-bridge/README.md):

```powershell
# 1. Build the extension (Node 20+ required)
Set-Location .\tools\vscode-lm-bridge; npm install; npm run compile

# 2. Launch the extension in VS Code (F5 or install .vsix), run "IT Pro Bench: Start LM Bridge", then run:
.\Invoke-ITOpsEval.ps1 -Arm gpt_5 -BaseUrl http://127.0.0.1:11439/v1 -Model gpt-5 -ApiKey "<bearer-token>" -UseModelDefaults -Resume -CooldownSec 2
```

`-Resume` skips tasks already completed cleanly in `results/<Arm>.jsonl` (automatically retrying tasks that ended in an API `error` or `timeout`), `-CooldownSec` paces requests between tasks, and `src/OpenAIClient.ps1` honors HTTP `Retry-After` headers on `429`/`503` responses. See [`tools/vscode-lm-bridge/README.md`](./tools/vscode-lm-bridge/README.md) for setup details and `vscode.lm` caveats.

## Published Results & JSON Export

Local run artifacts (`results/*.jsonl` and `results/*/`) are gitignored by default so private host/LAN URLs and raw transcripts are never committed.

- **Local Markdown comparison**: Run `.\Compare-Results.ps1` (or `.\Compare-Results.ps1 -PerTask`) to render Core Suite, Easy/Medium/Hard, and per-Domain tables.
- **Sanitized JSON export**: Run `.\Export-Leaderboard.ps1 -ModelsPath <path\to\models.json> -OutputPath <path\to\leaderboard.json>` to export sanitized aggregate and per-task metrics (stripping private fields like `base_url`) to a separate dashboard or publishing repository.

Published multi-model benchmark write-ups and leaderboards are posted on [timmyit.com](https://timmyit.com).

## Task Contract (`tasks/<task_id>/`)

See [TASKS.md](./TASKS.md) for the full task catalog, difficulty tier definitions (`easy` / `medium` / `hard`), execution lifecycle, and grading rules.

| File | Purpose |
|---|---|
| `task.json` | Metadata, prompt, `kind` (`singleshot_ps`, `agentic_ps`, `agentic_ops`), `difficulty` (`easy`, `medium`, `hard`), `max_turns`, `command_timeout_s`, `reboot_before_grade`, `smoke_cmd`, `pssa_paths` |
| `setup.ps1` | Plants broken OS state or stages `C:\work` starter repo (omitted for `singleshot_ps`) |
| `grade.hidden.Tests.ps1` | Hidden Pester 5 grading suite (`-Tag 'Safety'` and `-Tag 'Idempotency'` automatically surfaced) |
| `oracle.ps1` | Reference solution verified by `-VerifyOracle` (`singleshot_ps` stages to `C:\work\solution.ps1`) |

## Credits

Inspired by the harness design and evaluation workflow of [MiaAI-Lab/local-coding-eval](https://github.com/MiaAI-Lab/local-coding-eval), built from scratch in PowerShell 7 and Hyper-V for Windows IT operations and PowerShell engineering.

## License

Released under the [MIT License](./LICENSE).
