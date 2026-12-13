#!/usr/bin/env node
/**
 * EffTurboCache — Cross-platform CLI for AI coding agent control plane
 * Zero external Node dependencies (Node >= 18).
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const PKG_ROOT = path.resolve(__dirname, "..");

function printHelp() {
  console.log(`effturbocache v1.0.0 — AgentOps Control Plane CLI

Usage:
  effturbocache toggle <on|off|status> [--reason "<text>"]
                                                          Globally enable, bypass, or inspect EffTurboCache mode
  effturbocache codemap [--root <dir>] [--out <file>]     Generate 0-token @line CODEMAP.md
  effturbocache init-goal --pipeline <slug> --outcome "<text>" [--out <file>]
                                                          Scaffold agentops-goal/1 GOAL.json
  effturbocache check-goal <path> [--verify] [--force]    Evaluate GOAL.json SHIP_LOCK (0=GOAL_MET, 2=LOCKED; --verify runs verify_cmd)
  effturbocache proc-audit [--baseline <file> | --diff <file>] [--scope <substr>]
                                                          Snapshot or verify zero newly orphaned runtimes/servers
  effturbocache mcp-mem                                   Run portable SQLite FTS5 memory MCP server on stdio
  effturbocache doctor                                    Verify Node, Python FTS5, skills, codemap & plugin manifests
`);
}

function getEffHome() {
  return process.env.EFFTURBO_HOME || path.join(os.homedir(), ".effturbocache");
}

function getModeFilePath() {
  return path.join(getEffHome(), "mode.json");
}

function getModeState() {
  const modeEnv = String(process.env.EFFTURBO_MODE || "").trim().toLowerCase();
  const disabledEnv = String(process.env.EFFTURBO_DISABLED || "").trim();
  const modeFile = getModeFilePath();
  if (disabledEnv === "1" || modeEnv === "off" || modeEnv === "disabled") {
    return { enabled: false, source: "env", reason: "disabled via environment variable", path: modeFile };
  }
  if (modeEnv === "on" || modeEnv === "enabled") {
    return { enabled: true, source: "env", reason: "enabled via environment variable", path: modeFile };
  }
  if (fs.existsSync(modeFile)) {
    try {
      const data = JSON.parse(fs.readFileSync(modeFile, "utf8"));
      return {
        enabled: data.enabled !== false,
        source: "mode.json",
        reason: String(data.reason || ""),
        path: modeFile
      };
    } catch {}
  }
  return { enabled: true, source: "default", reason: "", path: modeFile };
}

function cmdToggle(argv = []) {
  const { pos, flags } = parseFlags(argv);
  const action = String(pos[0] || "status").trim().toLowerCase();
  const modeFile = getModeFilePath();
  if (action === "status") {
    const st = getModeState();
    console.log(`EFFTURBO_MODE=${st.enabled ? "ON" : "OFF"} | source=${st.source} | path=${st.path}${st.reason ? ` | reason=${st.reason}` : ""}`);
    process.exit(0);
  }
  if (action !== "on" && action !== "off") {
    console.error("Usage: effturbocache toggle <on|off|status> [--reason \"<text>\"]");
    process.exit(2);
  }
  const enabled = action === "on";
  const reason = typeof flags.reason === "string" ? flags.reason : "";
  const doc = {
    schema: "effturbocache-mode/1",
    enabled,
    updated_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z"),
    reason
  };
  fs.mkdirSync(path.dirname(modeFile), { recursive: true });
  fs.writeFileSync(modeFile, JSON.stringify(doc, null, 2) + "\n", "utf8");
  console.log(`EFFTURBO_MODE=${enabled ? "ON" : "OFF"} | path=${modeFile}${reason ? ` | reason=${reason}` : ""}`);
  process.exit(0);
}

function parseFlags(argv) {
  const pos = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const k = a.slice(2);
      const next = argv[i + 1];
      if (next !== undefined && !next.startsWith("--")) {
        flags[k] = next;
        i++;
      } else {
        flags[k] = true;
      }
    } else {
      pos.push(a);
    }
  }
  return { pos, flags };
}

function findPython() {
  const envPy = process.env.EFFTURBO_PYTHON;
  const cands = [envPy, "python3", "python", "py"].filter(Boolean);
  for (const bin of cands) {
    const args = bin === "py" ? ["-3", "-c", "import sqlite3, sys; sys.stdout.write(sys.executable)"]
                              : ["-c", "import sqlite3, sys; sys.stdout.write(sys.executable)"];
    const res = spawnSync(bin, args, { encoding: "utf8" });
    if (res.status === 0 && res.stdout.trim()) {
      return { bin, prefixArgs: bin === "py" ? ["-3"] : [], exe: res.stdout.trim() };
    }
  }
  return null;
}

function cmdCodemap(argv) {
  const { flags } = parseFlags(argv);
  const mode = getModeState();
  if (!mode.enabled && !flags.force) {
    console.log(`EFFTURBO_MODE=OFF | bypassed (codemap; source=${mode.source}; pass --force to run while off)`);
    process.exit(0);
  }
  const root = path.resolve(String(flags.root || process.cwd()));
  const out = path.resolve(String(flags.out || path.join(root, "CODEMAP.md")));
  const script = path.join(PKG_ROOT, "scripts", "gen-codemap.mjs");
  if (!fs.existsSync(script)) {
    console.error(`Missing codemap script: ${script}`);
    process.exit(1);
  }
  const res = spawnSync(process.execPath, [script, "--root", root, "--out", out], { stdio: "inherit" });
  process.exit(res.status ?? 1);
}

function cmdInitGoal(argv) {
  const { flags } = parseFlags(argv);
  const pipeline = String(flags.pipeline || "").trim();
  const outcome = String(flags.outcome || "").trim();
  if (!pipeline || !outcome) {
    console.error("Usage: effturbocache init-goal --pipeline <slug> --outcome \"<human outcome>\" [--out <file>]");
    process.exit(2);
  }
  const outPath = path.resolve(String(flags.out || path.join(process.cwd(), `${pipeline}.goal.json`)));
  const doc = {
    schema: "agentops-goal/1",
    pipeline,
    project: String(flags.project || pipeline),
    human_outcome: outcome,
    distilled_by: flags.spec ? "client_spec" : "coordinator_simplified",
    updated_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z"),
    requirements: [
      {
        id: "REQ-01",
        title: "Core implementation and unit tests pass",
        source: "coordinator_simplified",
        acceptance_check: "Targeted unit tests pass with exit code 0",
        owner_turn: "t1",
        status: "PENDING",
        evidence: ""
      },
      {
        id: "REQ-02",
        title: "Integration / end-to-end verification green",
        source: "coordinator_simplified",
        acceptance_check: "Full verification suite exits 0 with zero skipped or relaxed assertions",
        owner_turn: "t2",
        status: "PENDING",
        evidence: ""
      },
      {
        id: "REQ-03",
        title: "Clean closeout & Rule K zero-orphan audit",
        source: "process-hygiene Rule K",
        acceptance_check: "Clean git status and PROCESSES reports 0 unintended lingering processes",
        owner_turn: "t3",
        status: "PENDING",
        evidence: ""
      }
    ]
  };
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, JSON.stringify(doc, null, 2) + "\n", "utf8");
  console.log(`GOAL CREATED | path=${outPath} | reqs=${doc.requirements.length} | ship_lock=LOCKED`);
}

function cmdCheckGoal(argv) {
  const { pos, flags } = parseFlags(argv);
  const mode = getModeState();
  if (!mode.enabled && !flags.force) {
    console.log(`EFFTURBO_MODE=OFF | bypassed (check-goal; source=${mode.source}; pass --force to run while off)`);
    process.exit(0);
  }
  const runVerify = Boolean(flags.verify);
  const target = pos[0];
  if (!target) {
    console.error("Usage: effturbocache check-goal <path-to-goal.json> [--verify]");
    process.exit(2);
  }
  const full = path.resolve(target);
  let data;
  try {
    data = JSON.parse(fs.readFileSync(full, "utf8"));
  } catch (err) {
    console.error(`GOAL INVALID (${full}): ${err.message} | ship_lock=LOCKED`);
    process.exit(2);
  }
  if (data.schema !== "agentops-goal/1" || !Array.isArray(data.requirements) || data.requirements.length === 0) {
    console.error(`GOAL SCHEMA ERROR (${full}): expected schema=agentops-goal/1 with >=1 requirements | ship_lock=LOCKED`);
    process.exit(2);
  }
  let verified = 0;
  let failed = 0;
  let pending = 0;
  const openItems = [];
  for (const r of data.requirements) {
    const st = String(r.status || "PENDING").toUpperCase();
    const hasEvidence = String(r.evidence || "").trim().length > 0;
    const verifyCmd = String(r.verify_cmd || "").trim();

    if (runVerify && verifyCmd) {
      const vr = spawnSync(verifyCmd, { shell: true, cwd: path.dirname(full), encoding: "utf8" });
      if (vr.status === 0) {
        console.log(`[VERIFY PASS] ${r.id}: ${verifyCmd}`);
      } else {
        console.log(`[VERIFY FAIL exit=${vr.status ?? 1}] ${r.id}: ${verifyCmd}`);
        failed++;
        openItems.push(`${r.id}(VERIFY_CMD_FAIL)`);
        continue;
      }
    }

    if (st === "VERIFIED") {
      if (hasEvidence) {
        verified++;
      } else {
        failed++;
        openItems.push(`${r.id}(UNVERIFIED_NO_EVIDENCE)`);
      }
    } else if (st === "WAIVED_BY_OPERATOR") {
      verified++;
    } else if (st === "FAILED_VERIFY") {
      failed++;
      openItems.push(`${r.id}(FAILED_VERIFY)`);
    } else {
      pending++;
      openItems.push(`${r.id}(${st})`);
    }
  }
  const total = data.requirements.length;
  const locked = pending > 0 || failed > 0;
  console.log(`GOAL ${data.pipeline || path.basename(full)} | REQS: ${verified}/${total} VERIFIED | ${locked ? "SHIP_LOCKED" : "GOAL_MET"}`);
  if (openItems.length) {
    console.log(`OPEN: ${openItems.join(", ")}`);
  }
  process.exit(locked ? 2 : 0);
}

function listCandidateProcesses() {
  if (process.platform === "win32") {
    const ps = `$self = $PID; $caller = ${process.pid}; $rx = '^(node|python|pythonw|cloudflared|uvicorn|vite|chromium|msedge|chrome|cargo|java)\\.exe$'; @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $self -and $_.ProcessId -ne $caller -and $_.ParentProcessId -ne $self -and $_.Name -match $rx } | ForEach-Object { [pscustomobject]@{ pid = [int]$_.ProcessId; ppid = [int]$_.ParentProcessId; name = [string]$_.Name; cmd = [string]$_.CommandLine } }) | ConvertTo-Json -Compress`;
    const res = spawnSync("powershell", ["-NoProfile", "-NonInteractive", "-Command", ps], { encoding: "utf8" });
    if (res.status !== 0) {
      throw new Error((res.stderr || res.stdout || "powershell process query failed").trim());
    }
    const raw = (res.stdout || "").trim();
    if (!raw || raw === "null") return [];
    const parsed = JSON.parse(raw);
    const list = Array.isArray(parsed) ? parsed : [parsed];
    return list.filter((p) => p.pid !== process.pid && !(p.cmd && p.cmd.includes("effturbocache.mjs") && p.cmd.includes("proc-audit")));
  }
  const res = spawnSync("ps", ["-eo", "pid=,ppid=,comm=,args="], { encoding: "utf8" });
  if (res.status !== 0) {
    throw new Error((res.stderr || res.stdout || "ps query failed").trim());
  }
  const rx = /\b(node|python|python3|uvicorn|vite|cloudflared|chromium|chrome|cargo|java)\b/;
  const out = [];
  for (const line of (res.stdout || "").split("\n")) {
    const m = line.trim().match(/^(\d+)\s+(\d+)\s+(\S+)\s*(.*)$/);
    if (!m) continue;
    const pid = Number(m[1]);
    const ppid = Number(m[2]);
    const name = m[3];
    const cmd = m[4] || name;
    if (pid === process.pid || ppid === process.pid) continue;
    if (cmd.includes("effturbocache.mjs") && cmd.includes("proc-audit")) continue;
    if (!rx.test(name) && !rx.test(cmd)) continue;
    out.push({ pid, ppid, name, cmd });
  }
  return out;
}

function cmdProcAudit(argv = []) {
  const { flags } = parseFlags(argv);
  const scope = flags.scope ? String(flags.scope).toLowerCase() : "";
  let procs = listCandidateProcesses();
  if (scope) {
    procs = procs.filter((p) => (p.cmd || "").toLowerCase().includes(scope) || (p.name || "").toLowerCase().includes(scope));
  }
  if (flags.baseline) {
    const outPath = path.resolve(String(flags.baseline));
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    const payload = {
      schema: "effturbocache-proc-baseline/1",
      captured_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z"),
      platform: process.platform,
      scope: scope || null,
      pids: procs.map((p) => p.pid)
    };
    fs.writeFileSync(outPath, JSON.stringify(payload, null, 2) + "\n", "utf8");
    console.log(`PROC-AUDIT BASELINE SAVED | path=${outPath} | count=${procs.length}`);
    process.exit(0);
  }
  if (flags.diff) {
    const basePath = path.resolve(String(flags.diff));
    const base = JSON.parse(fs.readFileSync(basePath, "utf8"));
    const known = new Set(Array.isArray(base.pids) ? base.pids.map(Number) : []);
    const spawned = procs.filter((p) => !known.has(p.pid));
    if (spawned.length === 0) {
      console.log(`PROC-AUDIT CLEAN | new=0 | baseline=${known.size}`);
      process.exit(0);
    }
    for (const p of spawned) {
      console.log(`ORPHAN pid=${p.pid} ppid=${p.ppid} name=${p.name} cmd=${(p.cmd || "").slice(0, 160)}`);
    }
    console.log(`PROC-AUDIT UNSAFE | new=${spawned.length} | baseline=${known.size}`);
    process.exit(1);
  }
  for (const p of procs) {
    console.log(`${String(p.pid).padEnd(8)} ${String(p.ppid).padEnd(8)} ${String(p.name).padEnd(18)} ${(p.cmd || "").slice(0, 120)}`);
  }
  console.log(`ACTIVE_MATCHES=${procs.length} | MODE=inventory (informational; pass --baseline <file> then --diff <file> for a strict exit-code verdict)`);
  process.exit(0);
}

function cmdMcpMem() {
  const py = findPython();
  if (!py) {
    console.error("effturbocache mcp-mem requires Python 3 with sqlite3 FTS5 enabled.");
    process.exit(1);
  }
  const srv = path.join(PKG_ROOT, "mcp", "rig-mem", "server.py");
  const child = spawn(py.bin, [...py.prefixArgs, srv], { stdio: "inherit", env: process.env });
  child.on("exit", (code, sig) => {
    if (sig) process.kill(process.pid, sig);
    process.exit(code ?? 0);
  });
}

function cmdDoctor() {
  let ok = true;
  const rows = [];
  const nodeMajor = Number(process.versions.node.split(".")[0]);
  const nodePass = nodeMajor >= 18;
  if (!nodePass) ok = false;
  rows.push(["node", nodePass ? "PASS" : "FAIL", `v${process.versions.node} (>=18 required)`]);

  const py = findPython();
  let ftsOk = false;
  if (py) {
    const chk = spawnSync(py.bin, [...py.prefixArgs, "-c", "import sqlite3; c=sqlite3.connect(':memory:'); c.execute('CREATE VIRTUAL TABLE t USING fts5(x)'); print('FTS5_OK')"], { encoding: "utf8" });
    ftsOk = chk.status === 0 && chk.stdout.includes("FTS5_OK");
  }
  if (!ftsOk) ok = false;
  rows.push(["python_fts5", ftsOk ? "PASS" : "FAIL", py ? `${py.exe} (SQLite FTS5 ready)` : "Python 3 + sqlite3 FTS5 missing"]);

  const codemapScript = path.join(PKG_ROOT, "scripts", "gen-codemap.mjs");
  const cmExists = fs.existsSync(codemapScript);
  if (!cmExists) ok = false;
  rows.push(["codemap", cmExists ? "PASS" : "FAIL", cmExists ? "scripts/gen-codemap.mjs" : "missing"]);

  const expectedSkills = ["brief-v5", "codemap", "fast-tests", "opera-conductor", "process-hygiene", "ship-and-verify"];
  const missingSkills = expectedSkills.filter((s) => !fs.existsSync(path.join(PKG_ROOT, "skills", s, "SKILL.md")));
  if (missingSkills.length) ok = false;
  rows.push(["skills", missingSkills.length === 0 ? "PASS" : "FAIL", `${expectedSkills.length - missingSkills.length}/${expectedSkills.length} valid SKILL.md modules`]);

  const manifests = [".claude-plugin/marketplace.json", ".claude-plugin/plugin.json", ".mcp.json", "package.json"];
  let manErr = "";
  for (const m of manifests) {
    try {
      JSON.parse(fs.readFileSync(path.join(PKG_ROOT, m), "utf8"));
    } catch (e) {
      manErr = `${m}: ${e.message}`;
      break;
    }
  }
  if (manErr) ok = false;
  rows.push(["manifests", manErr ? "FAIL" : "PASS", manErr || `${manifests.length}/${manifests.length} valid JSON`]);

  const memHome = getEffHome();
  rows.push(["memory_home", "INFO", memHome]);
  const mode = getModeState();
  rows.push(["mode", mode.enabled ? "PASS" : "INFO", `${mode.enabled ? "ON" : "OFF"} (source=${mode.source})`]);

  for (const [k, st, detail] of rows) {
    console.log(`${k.padEnd(14)} ${st.padEnd(6)} ${detail}`);
  }
  process.exit(ok ? 0 : 1);
}

const [, , sub, ...rest] = process.argv;
if (!sub || sub === "-h" || sub === "--help" || sub === "help") {
  printHelp();
  process.exit(0);
}
if (sub === "toggle") cmdToggle(rest);
else if (sub === "codemap") cmdCodemap(rest);
else if (sub === "init-goal") cmdInitGoal(rest);
else if (sub === "check-goal") cmdCheckGoal(rest);
else if (sub === "proc-audit") cmdProcAudit(rest);
else if (sub === "mcp-mem") cmdMcpMem();
else if (sub === "doctor") cmdDoctor();
else {
  console.error(`Unknown subcommand: ${sub}`);
  printHelp();
  process.exit(2);
}
