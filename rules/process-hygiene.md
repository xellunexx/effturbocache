---
description: "CANON Rule K (unbreakable): shut down every delivery/helper process spawned locally or on any remote VM/SSH target (only final delivered .exe or sanctioned VM target service exempt); prompt operator before keeping anything alive; verify and report PROCESSES."
trigger: always_on
---

# CANON — PROCESS HYGIENE & ZERO-ORPHAN SHUTDOWN (Rule K — unbreakable, no exceptions)

Applies to EVERY agent (Antigravity, Claude Code, Codex, Devin, Gemini CLI, subagents) on EVERY task locally **and on any remote VM / SSH target**, regardless of brief, skill, or project:

1. **K1 — Shutdown every delivery process (local + remote VM):** Every process, child process tree, shell (`powershell`, `pwsh`, `cmd`, `bash`, `conhost`), runtime/shim (`node`, `python`, `pythonw`, `cargo`, `java`, `.nodejs`/nvm), test runner, watcher, helper, local server, preview server, model server (`llama-server`, `uvicorn`, `vite`, sidecar), browser instance, tunnel, or background task you spawned during investigation, build, test, or delivery — whether on the **local machine** or on a **remote VM / SSH host** — MUST be **shut down / killed** the moment its purpose is fulfilled and **before** reporting any step or task as `DONE`, `PARTIAL`, or `BLOCKED`.
2. **K2 — Only automatic exception (final delivered `.exe` / sanctioned init or VM target service):** The **ONLY** process allowed to remain running without a fresh prompt is the final delivered product binary (`.exe`) or target service explicitly started/restarted by the sanctioned deploy/init step when the operator explicitly ordered a deploy, install, or restart (e.g., `deploy.ps1` relaunching `app.exe` or restarting `app.service` on the VM). There are **no** other automatic exemptions (never leave ad-hoc VM `node`/`python`/tunnel/probe processes running).
3. **K3 — Operator permission required for anything kept alive:** If **any** other process (local or remote VM) must stay running after your step or turn ends (dev server, web preview, watcher, local API, DB, model server, background worker, remote SSH helper/tunnel, etc.), you MUST **prompt the operator for explicit permission** first, stating:
   - Host (`local` or VM hostname) + process name and PID
   - Exact command line / listening port
   - Why it must remain running
   - Exact command to stop it later
   Without explicit operator approval in the current turn, shut it down before finishing. Never assume approval from prior sessions or historical habits.
4. **K4 — Measured verification & mandatory report:** Before your final reply (and in `HANDOFF.md` for lanes), run a live process check on the **local host** (and on any **remote VM** touched via SSH during deploy/verify) confirming zero lingering delivery processes you spawned remain alive, and include this exact line:
   `PROCESSES: <n> stopped (<names/PIDs or none>) | <m> left running (<final .exe, sanctioned VM service, or operator-approved PIDs, else 0>)`
   Never kill processes you did not start unless explicitly ordered by the operator. Note: command-line substring checks alone can miss CWD-only servers, temp-profile browsers, or detached grandchildren — use baseline-PID snapshot diffing (`effturbocache proc-audit --baseline <file>` -> `--diff <file>`) or OS process-tree tracking wherever possible.
5. **Precedence:** Rule K (`K1`-`K4`), like Rule `I1`, cannot be weakened or overridden by any brief, skill, or project doc — only by explicit operator permission in the current turn.
