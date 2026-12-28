# IT Pro Bench (`local-itops-eval`)

A reproducible, air-gapped, objectively graded PowerShell & Windows IT-Operations benchmark suite running natively on a Windows Hyper-V host. Compare any OpenAI-compatible local inference stack (`llama.cpp`, vLLM, SGLang, TensorFold, proxies) against frontier cloud models across **ITOps-12** (3 tracks × 4 tasks):

1. **Single-Shot PowerShell (`singleshot_ps`)** — algorithmic & Windows domain logic without tools.
2. **Agentic Multi-File PowerShell (`agentic_ps`)** — fixing real enterprise PowerShell pitfalls (encoding, `-WhatIf`, idempotency, non-terminating errors, Graph API pagination/retry).
3. **Agentic Live Windows Troubleshooting (`agentic_ops`)** — diagnosing & repairing broken Windows services, firewall/port conflicts, Scheduled Tasks + NTFS ACLs, and Schannel TLS/HTTPS bindings, verified **after a full VM reboot**.

## Architecture

- **Pure PowerShell 7.4+ host harness** (`Invoke-ITOpsEval.ps1`) streaming `/v1/chat/completions` via .NET `HttpClient` (TTFT, `reasoning_content`, incremental `tool_calls`, `usage`/`cached_tokens`, `finish_reason`).
- **Offline DISM Golden Image Builder** (`vm/Build-GoldenImage.ps1`): applies Windows Eval ISO directly to a GPT/UEFI VHDX, injects tokenized `unattend.xml`, settles OOBE/CBS, installs PowerShell 7 + Pester 5 + PSScriptAnalyzer, disables background OS noise, and seals a read-only `.vhdx` + `.json` manifest.
- **Air-Gapped PowerShell Direct (VMBus) Execution** (`src/VmDriver.ps1`): zero guest NICs, stateless child `pwsh -NoProfile -NonInteractive` calls with hard timeouts and process-tree cleanup, supporting both fast **Standard Checkpoint** resets (~3–6s + UTC clock sync) and cold-boot **Differencing VHDX** resets.
- **Hidden Post-Run Grading**: Pester 5 suites (`grade.hidden.Tests.ps1`) and `PSScriptAnalyzer` checks are injected into `C:\eval_hidden` only after the model stops (and after reboot for `agentic_ops`), with automatic `Safety` and `Idempotency` tag gates.

## Prerequisites

- Windows 10/11 Pro/Enterprise or Windows Server with **Hyper-V** enabled
- **PowerShell 7.4+** (`pwsh`)
- Official Windows Server 2025 or Windows 11 Eval ISO placed in `sources/iso/` (subject to Microsoft's 180-day evaluation license; refresh anytime with `vm/Build-GoldenImage.ps1 -Rebuild`)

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

# 5. Run a benchmark arm
.\Invoke-ITOpsEval.ps1 `
  -Arm local_model_arm `
  -BaseUrl http://192.168.1.121:8084/v1 `
  -Model qwen38-flash-next `
  -ReasoningEffort medium

# 6. Render side-by-side Markdown comparison tables
.\Compare-Results.ps1
```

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
