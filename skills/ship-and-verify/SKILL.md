---
name: ship-and-verify
description: Canonical 6-step Ship Gate, Merge, Push, Sanctioned Deploy, Live Parity Verification, and Worktree Cleanup workflow for the Session Orchestrator once all pipeline slices pass and the operator gives explicit SHIP sign-off.
---

# Ship & Verify (`ship-and-verify`)

Mandatory procedure for Stage (C) of the Session Orchestrator whenever the operator explicitly authorizes `SHIP` (`Deploy allowed: yes`). Never bypass explicit operator authorization, never invent custom deploy steps when `maps/<project>/ENV.md` defines the sanctioned deploy recipe, and never edit external tool metadata directories manually.

## 6-Step Ship Pipeline

1. **Gate & Green Check:**
   - Confirm explicit operator `SHIP` authorization in the current session for the exact feature commit SHA.
   - Verify the feature worktree has `dirty=0`, all slices `DONE`, and full suite `0` failures (`npm_test_exit=0`, `tsc` / `build` clean, `lane-procs.ps1 -Mode Audit` exit `0`).

2. **Safe Set-Aside of Foreign Live-Checkout Dirty Files (Zero Data Loss):**
   - Check `git -C <liveCheckout> status --short`.
   - Back up any unrelated dirty files into `<OPS>\lanes\<project>-deploy-<ts>\setaside\` preserving relative paths, and record a SHA-256 manifest in `setaside-manifest.json`.
   - Clean the live checkout cleanly and assert `git -C <liveCheckout> status --porcelain` is empty before merging.

3. **Merge & Sync GitHub (`HEAD local == HEAD origin/main`):**
   - Run `git -C <liveCheckout> merge --ff-only <featureBranch>`.
   - Run `git -C <liveCheckout> push origin main`.
   - Assert `git -C <liveCheckout> rev-parse --short HEAD` equals `git -C <liveCheckout> rev-parse --short origin/main`.

4. **Fresh Build (Pinned Runtime) & Sanctioned Deploy:**
   - Prepend the pinned runtime from `maps/<project>/ENV.md` to `PATH`, run the production build command in `<liveCheckout>`, and confirm fresh bundle output.
   - Run ONLY the sanctioned deploy script from `maps/<project>/ENV.md` (e.g., `./deploy-to-vm.ps1`) and assert `DEPLOY_RESULT=OK commit <sha>`.

5. **Independent Live Verification:**
   - Verify over SSH (`ssh -o BatchMode=yes -o StrictHostKeyChecking=yes <vmHost>`) or local target:
     - Deployed commit file (`DEPLOYED_COMMIT`) matches `HEAD local` == `HEAD origin/main`.
     - Service unit is `active` (e.g., `systemctl is-active app.service` -> `active`).
     - Health endpoint returns `200` (e.g., `http://127.0.0.1:<port>/health`).
     - Database integrity check (`PRAGMA integrity_check` -> `ok`) passed.

6. **Post-Deploy Restore, Worktree Cleanup, Archive, Live Links & Rule K Audit (Local + Remote):**
   - Restore any set-aside metadata files byte-identically from `setaside/` (never overwriting newly merged repo code) and verify SHA-256 matches the pre-deploy manifest.
   - Safely unlink any `node_modules` junction on the feature worktree FIRST via `cmd /c rmdir "<worktree>\node_modules"` before running `git -C <liveCheckout> worktree remove "<worktree>"` and `git -C <liveCheckout> branch -d <featureBranch>`.
   - Archive the finished session via `orch-tick.ps1 -CloseSession <id> -CloseTag closed-shipped`.
   - Run Rule K live process check BOTH locally AND on the remote VM over SSH (confirming only sanctioned services run and 0 ad-hoc helpers/tunnels remain).
   - **Mandatory Live-Proof Output (Never claim "shipped" without clickable proof):** Every final ship report MUST include:
     1) A 3-way parity table proving **`HEAD local == HEAD GitHub == HEAD VM`**.
     2) The clickable **GitHub Commit URL** (`https://github.com/<owner>/<repo>/commit/<sha>`).
     3) Clickable **Live Public URLs** (verified HTTP `200` from the operator's host, covering `/` + every major new/changed route) + VM service & DB health checks.
     4) The Rule K `PROCESSES:` line covering local + VM checks.
