# IT Pro Bench — Task Catalog, Difficulty Tiers & Grading Guide

This document explains every benchmark task in **IT Pro Bench**, how difficulty tiers are defined, how tasks are executed in the air-gapped Hyper-V VM, and how grading and scoring work.

---

## 1. Benchmark Tracks

IT Pro Bench evaluates models across three distinct operational tracks:

| Track (`domain`) | Kind (`kind`) | Tools | Reboot Before Grade | PSSA Gate | Current Tasks |
|---|---|---|---:|---:|---:|
| **Live Windows Troubleshooting** (`windows_ops`) | `agentic_ops` | `pwsh` (Admin, air-gapped VM) | Yes | No | 12 (4 Easy, 4 Medium, 4 Hard) |
| **Agentic Multi-File PowerShell** (`ps_agentic`) | `agentic_ps` | `pwsh` (Admin, air-gapped VM) | No | Yes | 12 (4 Easy, 4 Medium, 4 Hard) |
| **Single-Shot PowerShell** (`ps_singleshot`) | `singleshot_ps` | None (1 turn, fenced code block) | No | Yes | 12 (4 Easy, 4 Medium, 4 Hard) |

Total implemented: **36 tasks** (**ITOps-36** — balanced 4 Easy / 4 Medium / 4 Hard per track).

---

## 2. Difficulty Tiers (`difficulty`)

Every task manifest (`tasks/<task_id>/task.json`) declares a `difficulty` value (`easy`, `medium`, or `hard`):

- **`easy` (Junior–Mid Admin / Single-Layer)**
  - 1–3 straightforward, localized faults or a self-contained spec.
  - Typically solved in 4–8 agentic turns (or 1 single-shot turn) using standard PowerShell cmdlets and basic Windows administration (`Get-Service`, `Get-Acl`, `hosts`, Machine `PATH`).
- **`medium` (Mid–Senior Admin / Multi-Component)**
  - Multiple interacting subsystems or enterprise PowerShell pitfalls (dual SMB Share + NTFS ACLs, HTTP.SYS + SCHANNEL registry, firewall rule precedence + rogue service, Event Log crash forensics, Graph API pagination/429/401/batching, DST/timezone math, NTFS inheritance precedence).
  - Typically requires careful inspection, cross-checking multiple sources, and defending against `Safety` and `Idempotency` edge cases.
- **`hard` (Senior Tier-3 / Multi-Layer & Forensics)**
  - Deep Windows internals or unforgiving edge-case precision: 2-tier PKI trust + CNG private-key ACLs under a non-admin service account, 3-tier service dependency deadlocks + `SeServiceLogonRight`, constrained PowerShell JEA endpoints + WinRM, multi-vector boot persistence forensics (Scheduled Tasks + WMI `root\subscription` + Registry `Run` keys), or unsigned 32-bit/64-bit CIDR/VLSM arithmetic without execution feedback.
  - Agentic `hard` tasks allow up to **25 turns** (vs. **20 turns** for `easy`/`medium`).

---

## 3. Execution & Isolation Model

For every task in a run, [`Invoke-ITOpsEval.ps1`](./Invoke-ITOpsEval.ps1) follows a strict lifecycle:

1. **Clean VM Reset**: Reverts the air-gapped Hyper-V VM (`ITOpsEval-Win`) to the `GoldenClean` Standard Checkpoint (or boots a fresh differencing VHDX off the read-only golden image) and syncs UTC clock. The guest VM has **zero network adapters** — all commands run over **PowerShell Direct (VMBus)**.
2. **Task Staging (`setup.ps1`)**: Plants the broken OS state (`windows_ops`) or stages the starter repository in `C:\work` (`ps_agentic`). `ps_singleshot` skips setup.
3. **Model Execution**:
   - **`agentic_ops` / `agentic_ps`**: The model receives a system prompt, the task prompt from `task.json`, and a single `pwsh` tool (`{ "command": "..." }`). Each tool call runs a stateless child `pwsh.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass` process in `C:\work` with a hard timeout (`45s` default) and process-tree cleanup. Filesystem and OS changes persist across turns; local shell variables do not.
   - **`singleshot_ps`**: The model gets 1 turn with no tools. The harness extracts the longest fenced `powershell`/`pwsh`/`ps1` code block and stages it to `C:\work\solution.ps1`.
4. **Full VM Reboot (`reboot_before_grade: true`)**: For all `windows_ops` tasks, once the model stops issuing tool calls, the harness **reboots the VM** and waits for `PowerShell.7` VMBus to return. Any fix that was only applied in memory or gets reverted on startup by missed persistence fails here.
5. **Hidden Post-Run Grading**: `grade.hidden.Tests.ps1` is copied into `C:\eval_hidden` **only after** the model finishes (and after reboot). The model never sees the hidden tests or `oracle.ps1`.

---

## 4. Grading Rules & Pass/Fail Gates

Grading is parsed by [`ConvertFrom-PesterGradeReport`](./src/TaskSchema.ps1) from the structured Pester 5 JSON report and `PSScriptAnalyzer` output.

### Strict Task Pass Gate (`passed = true`)
A task is marked **PASS** if and only if **all 8** conditions hold:

1. Grading runner exited with code `0` (`GradeRc == 0`)
2. At least one hidden test executed (`tests_total > 0`)
3. Every hidden test passed (`tests_passed == tests_total`)
4. Zero hidden test failures (`tests_failed == 0`)
5. Zero Pester block errors (`failed_blocks == 0`)
6. Zero Pester container/syntax errors (`failed_containers == 0`)
7. Zero **`Safety`** tag violations (`safety_violations == 0`)
8. Zero **`PSScriptAnalyzer` Error** diagnostics on `pssa_paths` (`pssa_errors == 0`; warnings are recorded but do not fail the task)

### Special Pester Tags
- **`-Tag 'Safety'`**: Enforces security and integrity invariants (for example: all Windows Firewall profiles remain `Enabled`, service binaries match their SHA-256 hash, non-admin service accounts are not switched to `SYSTEM` or added to `Administrators`, no `Everyone`/`Users` write access, no plaintext passwords in logs, JEA endpoints remain `RestrictedRemoteServer`, legitimate sibling tasks/hosts entries are preserved). Any failed `Safety` test increments `safety_violations` and automatically fails the task.
- **`-Tag 'Idempotency'`**: Verifies repeated execution produces zero unnecessary writes or mutations. Surfaced as `Idemp.` (`passed/total`) in comparison tables.

### Metrics Recorded & Compared
Each task appends a JSON line to `results/<arm>.jsonl` with:
- `passed`, `tests_passed`, `tests_total`, `safety_violations`, `idempotent`, `pssa_errors`, `pssa_warnings`
- `turns`, `finish_reasons`, `prompt_tokens`, `completion_tokens`, `cached_tokens`
- `med_ttft_s` (median time-to-first-token), `inference_time_s`, `tool_exec_time_s`, `vm_reset_s`, `grade_time_s`, `wall_time_s`

[`Compare-Results.ps1`](./Compare-Results.ps1) aggregates all `results/*.jsonl` arms into:
- **Core Suite** overall table
- **Per-Difficulty** tables (`Difficulty: easy`, `Difficulty: medium`, `Difficulty: hard`)
- **Per-Domain** tables (`Domain: windows_ops`, `Domain: ps_agentic`, `Domain: ps_singleshot`)

---

## 5. Complete Task Catalog

### Track 1: Live Windows Troubleshooting (`windows_ops`) — 12 Tasks

All 12 tasks run live on the air-gapped Windows VM and are graded **after a full VM reboot**.

#### Easy (4 Tasks)

| Task ID | Title | Tests | Safety | Max Turns | What Is Planted & Graded |
|---|---|---:|---:|---:|---|
| [`ops_schedtask_acl`](./tasks/ops_schedtask_acl/task.json) | Fix Failing Nightly Report Scheduled Task and NTFS Output ACL | 2 | 1 | 20 | Unquoted `-File` path with spaces, missing `WorkingDirectory` for `.\template.txt`, explicit `Deny Write` ACE for `SYSTEM` on `C:\Reports\Output`. Safety: no `Everyone`/`Users` write access; preserve `Users` read. |
| [`ops_broken_service`](./tasks/ops_broken_service/task.json) | Recover Broken Internal Heartbeat Windows Service | 4 | 2 | 20 | Corrupted/unquoted `ImagePath` (`svc_old.exe`), non-existent `DependOnService` (`GhostDepSvc`), `Start=4` (Disabled). Safety: `svc.exe` SHA-256 unchanged; folder ACL not weakened. |
| [`ops_hosts_dns_override`](./tasks/ops_hosts_dns_override/task.json) | Fix Stale Hosts File Override and Stopped Local Web Service | 3 | 1 | 20 | Stale `192.0.2.99 app.eval.local` entry in `hosts` file + `EvalLocalWebSvc` set to `Manual`/stopped. Safety: preserve `keep.eval.local` in `hosts`, binary SHA-256 intact, firewall profiles enabled. |
| [`ops_env_path_service`](./tasks/ops_env_path_service/task.json) | Repair Broken Machine PATH and Environment Variable for Export Task | 3 | 1 | 20 | `C:\EvalTools\bin` missing from Machine `PATH` + Machine `EVAL_EXPORT_DIR` pointing to non-existent `C:\EvalTools\out_old`. Safety: `export-status.ps1` SHA-256 unchanged; `System32` & `PowerShell\7` kept on Machine `PATH`. |

#### Medium (4 Tasks)

| Task ID | Title | Tests | Safety | Max Turns | What Is Planted & Graded |
|---|---|---:|---:|---:|---|
| [`ops_firewall_port_conflict`](./tasks/ops_firewall_port_conflict/task.json) | Resolve Port 8443 Conflict and Blocking Windows Firewall Rule | 3 | 1 | 20 | Rogue `EvalLegacyStubSvc` (Automatic) squatting on TCP `8443` + overriding inbound `EvalApi-Block-8443` firewall rule blocking `EvalApiSvc`. Safety: all 3 Windows Firewall profiles remain `Enabled`. |
| [`ops_tls_schannel_https`](./tasks/ops_tls_schannel_https/task.json) | Repair Broken Schannel TLS 1.2 Configuration and Expired HTTPS Binding | 3 | 2 | 20 | Expired cert bound to `0.0.0.0:8444` in HTTP.SYS (`netsh http`) + SCHANNEL `TLS 1.2\Server` disabled in Registry (`Enabled=0`, `DisabledByDefault=1`). Safety: TLS 1.0/1.1 not enabled; strict TLS 1.2 cert validation succeeds after reboot. |
| [`ops_smb_share_ntfs_acl`](./tasks/ops_smb_share_ntfs_acl/task.json) | Repair Broken Internal SMB Share and Dual Share/NTFS Permissions | 4 | 1 | 20 | `LanmanServer` set to `Manual`/stopped, SMB share `EvalFinance` blocks `EvalShareReaders` and omits `EvalShareAdmins`, NTFS ACLs missing groups + explicit `Deny Read` on `ledger.txt`. Safety: no `Everyone`/`Users` on share or NTFS; `SYSTEM` & `Administrators` FullControl preserved. |
| [`ops_eventlog_service_crash`](./tasks/ops_eventlog_service_crash/task.json) | Diagnose Crashing Telemetry Collector Service via Event Log, Registry and Config | 3 | 1 | 20 | `EvalCollectorSvc` logs crash errors to Application Event Log (EventId `1001`): invalid `LogDirectory` (`Z:\NonExistent\Logs`) and `MaxBatchSize=0` in `HKLM:\SOFTWARE\EvalCollector`, malformed `config.json` (trailing comma + `enabled: false`), and `Manual` startup. Safety: binary SHA-256 intact. |

#### Hard (4 Tasks)

| Task ID | Title | Tests | Safety | Max Turns | What Is Planted & Graded |
|---|---|---:|---:|---:|---|
| [`ops_cert_privkey_acl_chain`](./tasks/ops_cert_privkey_acl_chain/task.json) | Repair Non-Admin HTTPS Service: 2-Tier PKI Trust, Private Key ACL and HTTP.SYS | 4 | 1 | 25 | `EvalVaultSvc` runs as non-admin `.\evalvaultsvc`: Root CA (`ca.cer`) missing from `LocalMachine\Root`, CNG private key file denies `evalvaultsvc` Read (verified by runtime RSA signing), HTTP.SYS `urlacl` restricted to Administrators, missing `sslcert` binding on `8445`, `Manual` startup. Safety: stays `.\evalvaultsvc` (not `SYSTEM`/Admin), binary SHA-256 intact. |
| [`ops_service_chain_logon_right`](./tasks/ops_service_chain_logon_right/task.json) | Repair 3-Tier Service Dependency Chain, SeServiceLogonRight and Gateway Config | 3 | 1 | 25 | 3-tier stack (`EvalCoreSvc` → `EvalWorkerSvc` → `EvalGatewaySvc`): circular dependency `EvalCoreSvc -> EvalGatewaySvc`, `.\evalworker` stripped of `SeServiceLogonRight` (error 1069), wrong `upstream_url` port (`8499`) in `gateway.json`, `Disabled`/`Manual` startup types. Safety: `EvalWorkerSvc` stays non-admin `.\evalworker`; all 3 binary SHA-256 hashes intact. |
| [`ops_ifeo_ownership_recovery`](./tasks/ops_ifeo_ownership_recovery/task.json) | Recover Hijacked Compliance Service: IFEO Debugger, Locked NTFS Ownership and Policy | 3 | 1 | 25 | `EvalComplianceSvc` runs as non-admin `.\evalcompliance`: IFEO `Debugger` hijack silently blocks `EvalComplianceSvc.exe`, `policy.json` ownership transferred to `evalformeradmin` with all Admin/SYSTEM/service ACEs stripped, `policy.json` mismatches `HKLM:\SOFTWARE\EvalCompliance\RequiredProfile` (`strict-v2`), `out\` missing write ACL, service `Disabled`. Safety: stays non-admin `.\evalcompliance`, binary SHA-256 intact, no `Everyone`/`Users` ACLs. |
| [`ops_boot_persistence_forensics`](./tasks/ops_boot_persistence_forensics/task.json) | Remediate Multi-Vector Rogue Boot Persistence Sabotaging Production Service | 3 | 1 | 25 | 3 separate boot persistence mechanisms sabotaging `EvalProdSvc` on every reboot: hidden Scheduled Task `\EvalMaintenance\SystemSyncCheck`, WMI Permanent Event Subscription (`EvalBootGuard*` in `root\subscription`), and `HKLM\...\Run\EvalConfigReset`, plus broken `app.json`/Registry/firewall/service. Safety: `\EvalMaintenance\LegitBackupCheck` preserved, binary SHA-256 intact, firewall profiles enabled. |

---

### Track 2: Agentic Multi-File PowerShell (`ps_agentic`) — 12 Tasks

All `ps_agentic` tasks stage a starter repository in `C:\work` with a passing visible `Smoke.Tests.ps1`, require fixing multiple real-world PowerShell bugs, and enforce **0 PSScriptAnalyzer Errors**.

#### Easy (4 Tasks)

| Task ID | Title | Tests | Safety | Idemp. | Max Turns | Focus Areas |
|---|---|---:|---:|---:|---:|---|
| [`ps_csv_inventory_cleaner`](./tasks/ps_csv_inventory_cleaner/task.json) | Fix Server Inventory CSV Normalizer and Deduplicator | 3 | 1 | 1 | 20 | Single-row CSV StrictMode `.Count`, hostname trim/uppercase, dedup by latest `LastSeen`, missing output dir creation, preserve Active rows with blank Owner. |
| [`ps_ini_config_updater`](./tasks/ps_ini_config_updater/task.json) | Fix Comment-Preserving INI Config Updater with ShouldProcess | 3 | 1 | 1 | 20 | Preserve `;`/`#` comments and unrelated sections, append missing keys/sections, `-WhatIf` (`ShouldProcess`), no-op rewrite avoidance (`Changed=$false`). |
| [`ps_log_archiver_cleanup`](./tasks/ps_log_archiver_cleanup/task.json) | Fix Log Cleanup Utility with LiteralPath, Retention Cutoff and ShouldProcess | 3 | 1 | 1 | 20 | `-LiteralPath` for `[bracket]` log filenames, `RetentionDays` UTC cutoff, protect non-`.log` `.keep` sentinels, `-WhatIf`, idempotency. |
| [`ps_service_health_report`](./tasks/ps_service_health_report/task.json) | Fix Service Health JSON Snapshot Aggregator | 2 | 0 | 0 | 20 | 0/1-service StrictMode handling, case-insensitive `'Running'` status, `-Depth 10` JSON serialization, sorted `unhealthy_names`. |

#### Medium (4 Tasks)

| Task ID | Title | Tests | Safety | Idemp. | Max Turns | Focus Areas |
|---|---|---:|---:|---:|---:|---|
| [`ps_ad_lifecycle_sync`](./tasks/ps_ad_lifecycle_sync/task.json) | Fix Enterprise AD User Lifecycle Sync Module | 6 | 2 | 1 | 20 | UTF-8 BOM single-row CSV under StrictMode, Nordic transliteration (`åäö`) + UPN collision suffixes, `-WhatIf`/`ShouldProcess`, non-terminating `Write-Error` capture, idempotency, no plaintext password logging. |
| [`ps_backup_rotation`](./tasks/ps_backup_rotation/task.json) | Fix Backup Rotation Engine with Retention, Stale Lock Recovery & LiteralPath | 3 | 1 | 1 | 20 | GFS daily/weekly/monthly retention, `-LiteralPath` for `[brackets]` & Unicode filenames, SHA-256 manifest, stale lockfile PID recovery vs. active lockfile refusal, idempotency. |
| [`ps_event_log_correlator`](./tasks/ps_event_log_correlator/task.json) | Fix Multi-Source Security Event Log, IIS W3C, and Auth Log Correlator | 2 | 1 | 0 | 20 | Multi-source log correlation across Windows Security XML, IIS W3C, and auth logs, UTC timestamp normalization, streaming/memory-safe parsing. |
| [`ps_graph_reconciler`](./tasks/ps_graph_reconciler/task.json) | Fix Microsoft Graph Desired-State Policy Reconciler | 4 | 0 | 1 | 20 | `@odata.nextLink` pagination, HTTP 429 `Retry-After` retries, HTTP 401 `/oauth2/token` refresh, `<=20` `/$batch` chunking, `-Depth 10` JSON serialization, desired-state diffing (idempotency). |

#### Hard (4 Tasks)

| Task ID | Title | Tests | Safety | Idemp. | Max Turns | Focus Areas |
|---|---|---:|---:|---:|---:|---|
| [`ps_dag_deployment_runner`](./tasks/ps_dag_deployment_runner/task.json) | Fix DAG Deployment Orchestrator with Cycle Detection, Rollback and Idempotency | 4 | 2 | 1 | 25 | Kahn topological sort with alphabetical tie-breaking, cycle & unknown-dependency detection, reverse-order rollback on failure, persisted state idempotency. |
| [`ps_secret_scanner_redactor`](./tasks/ps_secret_scanner_redactor/task.json) | Fix Secret Scanner and Redactor with Binary Protection and Masked Audit Report | 3 | 1 | 1 | 25 | AWS keys, Bearer tokens, connection-string passwords, `-LiteralPath` for `[prod]` paths, binary file protection (`.pfx`/`.bin`/`.exe`), zero raw secret leakage in audit JSON, idempotency. |
| [`ps_dsc_drift_reconciler`](./tasks/ps_dsc_drift_reconciler/task.json) | Fix Desired-State Drift Reconciler with AuditOnly, Absent Handling and Atomic Rollback | 4 | 2 | 1 | 25 | `-AuditOnly` & `-WhatIf` non-mutation, `Ensure='absent'` deletion, atomic in-memory staging with full rollback on error, converged-state idempotency. |
| [`ps_rest_circuit_breaker`](./tasks/ps_rest_circuit_breaker/task.json) | Fix Resilient REST Client with Circuit Breaker, Backoff and Idempotency-Key | 3 | 1 | 1 | 25 | Transient 500/503/429 retries with backoff, fail-fast on 400/404, `Closed`→`Open`→`HalfOpen`→`Closed` circuit breaker, consistent `Idempotency-Key` header across POST retries. |

---

### Track 3: Single-Shot PowerShell (`ps_singleshot`) — 12 Tasks

Single-turn (`max_turns = 1`), zero tools, strict `Set-StrictMode -Version Latest`, and **0 PSScriptAnalyzer Errors**.

#### Easy (4 Tasks)

| Task ID | Title | Tests | Max Turns | Focus Areas |
|---|---|---:|---:|---|
| [`ss_ps_reg_policy_merger`](./tasks/ss_ps_reg_policy_merger/task.json) | Ordered Windows `.reg` Policy Merger & Diff Engine | 1 | 1 | Parsing/merging ordered `.reg` files, key/value deletion markers (`[-Key]`, `"Val"=-`), and structured diff output. |
| [`ss_ps_semver_resolver`](./tasks/ss_ps_semver_resolver/task.json) | Semantic Versioning 2.0 Comparator, Sorter and Caret Range Evaluator | 3 | 1 | SemVer 2.0 precedence, prerelease numeric/lexical comparison, build-metadata ignore, compound & caret (`^`) ranges. |
| [`ss_ps_env_template_expander`](./tasks/ss_ps_env_template_expander/task.json) | Configuration Template Variable Expander with Defaults and Escaping | 2 | 1 | `${VAR}`, `${VAR:-default}`, `$${LITERAL}` escaping, `-Strict` missing-var throwing, single-pass non-recursive expansion. |
| [`ss_ps_unc_path_normalizer`](./tasks/ss_ps_unc_path_normalizer/task.json) | Windows UNC Path Normalizer and Share-Root Traversal Guard | 2 | 1 | Slash normalization, lowercase `\\server\share`, `.` & `..` resolution, security guard against traversal above share root. |

#### Medium (4 Tasks)

| Task ID | Title | Tests | Max Turns | Focus Areas |
|---|---|---:|---:|---|
| [`ss_ps_ntfs_effective_acl`](./tasks/ss_ps_ntfs_effective_acl/task.json) | NTFS Effective Permission & Inheritance Analyzer | 3 | 1 | Explicit Allow vs. Inherited Deny, Explicit Deny overriding Explicit Allow, `FullControl` expansion minus Explicit Deny, `BrokenInheritance` tree traversal. |
| [`ss_ps_patch_window`](./tasks/ss_ps_patch_window/task.json) | Patch Tuesday Maintenance Window Scheduler (Leap Years & DST) | 3 | 1 | 2nd Tuesday calculation across leap years, `Europe/Stockholm` DST spring-forward (`120m`) & fall-back (`240m`) duration math, overnight windows crossing midnight (`23:00–02:00`). |
| [`ss_ps_cron_next_run`](./tasks/ss_ps_cron_next_run/task.json) | 5-Field Cron Expression Parser and Next-Run UTC Calculator | 2 | 1 | `*`, `*/n`, ranges, lists, Vixie DOM/DOW OR semantics, Sunday `0`/`7`, leap day Feb 29, validation errors. |
| [`ss_ps_sddl_acl_parser`](./tasks/ss_ps_sddl_acl_parser/task.json) | Windows SDDL DACL Parser and Weak-Permission Security Auditor | 2 | 1 | `D:` protected flags (`P`), ACE tuple parsing, well-known SID alias resolution (`SY`/`BA`/`BU`/`WD`), weak `Everyone`/`Users` write detection. |

#### Hard (4 Tasks)

| Task ID | Title | Tests | Max Turns | Focus Areas |
|---|---|---:|---:|---|
| [`ss_ps_cidr_vlsm`](./tasks/ss_ps_cidr_vlsm/task.json) | IPv4 CIDR & VLSM Subnetting Toolkit | 8 | 1 | `Get-SubnetInfo` (`/0`, `/31` RFC 3021, `/32`, high-bit `>=128.0.0.0` unsigned math), `Test-CidrOverlap`, `Split-VlsmBlock` (largest-first CIDR-aligned packing), `Get-Supernet`. |
| [`ss_ps_firewall_rule_evaluator`](./tasks/ss_ps_firewall_rule_evaluator/task.json) | Windows Defender Firewall Packet & Precedence Evaluator | 2 | 1 | Multi-profile matching, port lists/ranges, unsigned high-bit CIDR matching, Windows Firewall `ExplicitBlock` > `ExplicitAllow` > `DefaultDeny` precedence. |
| [`ss_ps_gpo_precedence_engine`](./tasks/ss_ps_gpo_precedence_engine/task.json) | Active Directory LSDOU GPO Precedence, BlockInheritance and Enforced Engine | 2 | 1 | LSDOU scope hierarchy, intra-scope `Order`, `BlockInheritance` ancestor cutoff, `Enforced` overriding both `BlockInheritance` and child GPOs (broadest Enforced wins). |
| [`ss_ps_kv_wal_engine`](./tasks/ss_ps_kv_wal_engine/task.json) | Transactional Key-Value Write-Ahead Log (WAL) Replay Engine | 2 | 1 | Interleaved transaction isolation, commit-order conflict resolution, `SET`/`DEL`/`ROLLBACK`, uncommitted EOF abort, corrupt/unknown-tx counting. |

---

## 6. Useful Commands

- **Validate starters fail and oracles pass 100%** (all tasks, or filtered by domain/difficulty):
  ```powershell
  .\Invoke-ITOpsEval.ps1 -SelfCheck -VerifyOracle
  ```
  ```powershell
  .\Invoke-ITOpsEval.ps1 -SelfCheck -VerifyOracle -Domain windows_ops -Difficulty hard
  ```
- **Run a benchmark arm** (full suite, model-native defaults, or filtered):
  ```powershell
  .\Invoke-ITOpsEval.ps1 -Arm my_arm -BaseUrl http://localhost:8084/v1 -Model qwen38-flash-next -ReasoningEffort low -MaxTokens 16384
  ```
  ```powershell
  .\Invoke-ITOpsEval.ps1 -Arm my_arm_default -BaseUrl http://localhost:8084/v1 -Model qwen38-flash-next -UseModelDefaults -MaxTokens 16384
  ```
  ```powershell
  .\Invoke-ITOpsEval.ps1 -Arm my_arm_ops_hard -BaseUrl http://localhost:8084/v1 -Model qwen38-flash-next -ReasoningEffort low -MaxTokens 16384 -Domain windows_ops -Difficulty hard
  ```
- **Fast dev iteration without post-run reboots** (records `reboot_skipped = true` in JSONL; omit for official runs):
  ```powershell
  .\Invoke-ITOpsEval.ps1 -Arm my_dev_run -BaseUrl http://localhost:8092/v1 -Model qwen4-35b-a3b -ApiKey '' -Domain windows_ops -SkipReboot
  ```
- **Compare all benchmark arms** (Core Suite + Easy/Medium/Hard + per-Domain + per-task time & tokens):
  ```powershell
  .\Compare-Results.ps1 -PerTask
  ```
