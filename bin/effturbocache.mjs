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
  effturbocache codemap [--root <dir>] [--out <file>]     Generate 0-token @line CODEMAP.md
  effturbocache init-goal --pipeline <slug> --outcome "<text>" [--out <file>]
                                                          Scaffold agentops-goal/1 GOAL.json
  effturbocache check-goal <path>                         Evaluate GOAL.json SHIP_LOCK (0=GOAL_MET, 2=LOCKED)
  effturbocache proc-audit                                Audit lingering dev servers, runtimes, tunnels & browsers
  effturbocache mcp-mem                                   Run portable SQLite FTS5 memory MCP server on stdio
  effturbocache doctor                                    Verify Node, Python FTS5, skills, codemap & plugin manifests
`);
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
  const { pos } = parseFlags(argv);
  const target = pos[0];
  if (!target) {
    console.error("Usage: effturbocache check-goal <path-to-goal.json>");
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
    if (st === "VERIFIED" || st === "WAIVED_BY_OPERATOR" || st === "WAIVED_BY_XEL") {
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

function cmdProcAudit() {
  const isWin = process.platform === "win32";
  if (isWin) {
    const ps = `Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.Name -match '^(node|python|pythonw|cloudflared|uvicorn|vite|chromium|msedge|chrome|cargo|java)\\.exe$' } | Select-Object ProcessId,ParentProcessId,Name,CommandLine | Format-Table -AutoSize`;
    const res = spawnSync("powershell", ["-NoProfile", "-NonInteractive", "-Command", ps], { encoding: "utf8" });
    if (res.stdout) process.stdout.write(res.stdout);
    if (res.stderr && res.status !== 0) process.stderr.write(res.stderr);
    console.log("Rule K reminder: shut down any temporary delivery processes you spawned before finishing.");
    process.exit(res.status ?? 0);
  } else {
    const res = spawnSync("ps", ["-eo", "pid,ppid,comm,args"], { encoding: "utf8" });
    const lines = (res.stdout || "").split("\n");
    const header = lines[0] || "PID PPID COMM ARGS";
    const hits = lines.slice(1).filter((l) => /\b(node|python|python3|uvicorn|vite|cloudflared|chromium|chrome)\b/.test(l) && !l.includes("effturbocache proc-audit"));
    console.log(header);
    for (const h of hits) console.log(h);
    console.log(`ACTIVE_MATCHES=${hits.length} (verify none are your own orphan helpers per Rule K)`);
    process.exit(0);
  }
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

  const memHome = process.env.EFFTURBO_HOME || path.join(os.homedir(), ".effturbocache");
  rows.push(["memory_home", "INFO", memHome]);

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
if (sub === "codemap") cmdCodemap(rest);
else if (sub === "init-goal") cmdInitGoal(rest);
else if (sub === "check-goal") cmdCheckGoal(rest);
else if (sub === "proc-audit") cmdProcAudit();
else if (sub === "mcp-mem") cmdMcpMem();
else if (sub === "doctor") cmdDoctor();
else {
  console.error(`Unknown subcommand: ${sub}`);
  printHelp();
  process.exit(2);
}
