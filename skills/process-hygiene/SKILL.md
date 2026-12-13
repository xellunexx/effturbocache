---
name: process-hygiene
description: CANON Rule K (unbreakable): verify and shut down every temporary server, watcher, browser, shell, runtime, and remote SSH tunnel spawned during a task before reporting DONE, PARTIAL, or BLOCKED, reporting an explicit PROCESSES audit line.
---

# Zero-Orphan Process Hygiene (`Rule K`)

Applies to **every** agent and subagent on **every** task locally and on remote SSH/VM targets.

## The 4 Rules (`K1–K4`)

1. **K1 — Shutdown every delivery process (Local + Remote VM):**
   - Every child shell, runtime (`node`, `python`, `cargo`, `java`), test runner, watcher, local dev/preview server, headless browser (`chromium`/`playwright`), model server, tunnel (`cloudflared`, `ssh -L/-R`), or background helper spawned during investigation, build, test, or verification MUST be killed once its job completes and **before** reporting `DONE`, `PARTIAL`, or `BLOCKED`.
2. **K2 — Sole automatic exception:**
   - Only a final delivered product binary (`.exe`) or target system service explicitly started/restarted by a sanctioned deploy script when the operator ordered a deploy/restart may stay running unattended. Never leave ad-hoc probes or tunnels alive.
3. **K3 — Explicit permission for anything else:**
   - If a dev server, preview, tunnel, or worker must stay live after your turn ends, ask the operator first with exact **host, process name, PID, port/command, reason, and stop command**.
4. **K4 — Live Verification & Mandatory Audit Line:**
   - Always run a live OS check before your final reply (and `effturbocache proc-audit` or native OS check):
     - **Windows PowerShell:** `Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'node|python|cloudflared|chromium' } | Select-Object ProcessId,Name,CommandLine`
     - **macOS / Linux:** `ps -eo pid,ppid,comm,args | grep -E 'node|python|uvicorn|vite|cloudflared|chromium' | grep -v grep`
     - **Built-in CLI:** `effturbocache proc-audit`
   - End your final message with the exact measured line:
     ```text
     PROCESSES: <n> stopped (<names/PIDs or none>) | <m> left running (<sanctioned/approved PIDs, else 0>)
     ```
