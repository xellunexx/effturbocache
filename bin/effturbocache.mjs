#!/usr/bin/env node
/**
 * EffTurboCache — Cross-platform CLI for AI coding agent control plane
 * Zero external Node dependencies (Node >= 18).
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import crypto from "node:crypto";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const PKG_ROOT = path.resolve(__dirname, "..");

function printHelp() {
  console.log(`effturbocache v1.1.0 — Modular Agent Workflow Toolkit (Portable Core)

Usage:
  effturbocache toggle <on|off|status> [--reason "<text>"]
                                                          Globally enable, bypass, or inspect EffTurboCache mode
  effturbocache codemap [--root <dir>] [--out <file>]     Generate 0-token @line CODEMAP.md
  effturbocache init-goal --pipeline <slug> --outcome "<text>" [--out <file>]
                                                          Scaffold agentops-goal/1 GOAL.json
  effturbocache seal-goal <path> [--manifest-dir <dir>]   Seal authoritative GOAL manifest outside the repo
  effturbocache check-goal <path> [--verify] [--strict] [--waiver-dir <dir>] [--manifest-dir <dir>] [--require-seal] [--force] [--allow-bypass]
                                                          Evaluate GOAL.json SHIP_LOCK (0=GOAL_MET, 2=LOCKED, 3=BYPASSED)
  effturbocache waive <goal.json> --req <REQ-ID> --operator <name> --reason "<why>" [--waiver-dir <dir>]
                                                          Issue an external SHA-256 operator waiver receipt outside the repo
  effturbocache proc-audit [--baseline <file> | --diff <file>] [--scope <substr>]
                                                          Snapshot or verify zero newly orphaned runtimes/servers (pid:start)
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

const BOOL_FLAGS = new Set([
  "verify",
  "strict",
  "force",
  "allow-bypass",
  "require-seal",
  "help",
  "h"
]);

function parseFlags(argv) {
  const pos = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const raw = a.slice(2);
      const eq = raw.indexOf("=");
      if (eq >= 0) {
        const k = raw.slice(0, eq);
        const v = raw.slice(eq + 1);
        flags[k] = BOOL_FLAGS.has(k) ? (v !== "false" && v !== "0") : v;
      } else if (BOOL_FLAGS.has(raw)) {
        flags[raw] = true;
      } else {
        const next = argv[i + 1];
        if (next !== undefined && !next.startsWith("--")) {
          flags[raw] = next;
          i++;
        } else {
          flags[raw] = true;
        }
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

function defaultWaiverDir(flags = {}) {
  if (typeof flags["waiver-dir"] === "string" && flags["waiver-dir"].trim()) {
    return path.resolve(flags["waiver-dir"].trim());
  }
  return path.join(getEffHome(), "waivers");
}

function defaultManifestDir(flags = {}) {
  if (typeof flags["manifest-dir"] === "string" && flags["manifest-dir"].trim()) {
    return path.resolve(flags["manifest-dir"].trim());
  }
  return path.join(getEffHome(), "goals");
}

function isSubpathOrSame(parentDir, childPath) {
  const p = path.resolve(parentDir);
  const c = path.resolve(childPath);
  const rel = path.relative(process.platform === "win32" ? p.toLowerCase() : p, process.platform === "win32" ? c.toLowerCase() : c);
  return rel === "" || (!rel.startsWith(".." + path.sep) && rel !== ".." && !path.isAbsolute(rel));
}

function safeSlug(s) {
  return String(s || "").replace(/[^a-zA-Z0-9._-]+/g, "_");
}

function shortHash8(text) {
  return crypto.createHash("sha256").update(String(text), "utf8").digest("hex").slice(0, 8);
}

function waiverFilePath(waiverDir, pipeline, reqId) {
  const h = shortHash8(`${pipeline}\0${reqId}`);
  return path.join(waiverDir, `${safeSlug(pipeline)}--${safeSlug(reqId)}-${h}.waiver.json`);
}

function manifestFilePath(manifestDir, pipeline) {
  const h = shortHash8(String(pipeline || ""));
  return path.join(manifestDir, `${safeSlug(pipeline)}-${h}.manifest.json`);
}

function computeReqSha256(pipeline, req) {
  const payload = JSON.stringify({
    pipeline: String(pipeline || ""),
    id: String(req?.id || ""),
    title: String(req?.title || ""),
    acceptance_check: String(req?.acceptance_check || ""),
    source: String(req?.source || ""),
    verify_cmd: req?.verify_cmd ?? ""
  });
  return crypto.createHash("sha256").update(payload, "utf8").digest("hex");
}

function computeGoalManifestSha256(data) {
  const payload = JSON.stringify({
    pipeline: String(data?.pipeline || ""),
    requirements: (Array.isArray(data?.requirements) ? data.requirements : []).map((r) => ({
      id: String(r?.id || "").trim(),
      title: typeof r?.title === "string" ? r.title : "",
      source: typeof r?.source === "string" ? r.source : "",
      acceptance_check: typeof r?.acceptance_check === "string" ? r.acceptance_check : "",
      verify_cmd: r?.verify_cmd ?? ""
    }))
  });
  return crypto.createHash("sha256").update(payload, "utf8").digest("hex");
}

function computeHmacOver(objWithoutHmac, secret) {
  return crypto.createHmac("sha256", String(secret)).update(JSON.stringify(objWithoutHmac), "utf8").digest("hex");
}

function computeWaiverHmac(receipt, secret) {
  return computeHmacOver({
    schema: receipt.schema,
    pipeline: receipt.pipeline,
    req_id: receipt.req_id,
    req_sha256: receipt.req_sha256,
    operator: receipt.operator,
    reason: receipt.reason,
    issued_utc: receipt.issued_utc
  }, secret);
}

function computeManifestHmac(manifest, secret) {
  return computeHmacOver({
    schema: manifest.schema,
    pipeline: manifest.pipeline,
    goal_sha256: manifest.goal_sha256,
    sealed_utc: manifest.sealed_utc
  }, secret);
}

function timingSafeHexEqual(a, b) {
  const s1 = String(a || "");
  const s2 = String(b || "");
  if (!/^[0-9a-f]{64}$/i.test(s1) || !/^[0-9a-f]{64}$/i.test(s2)) return false;
  const b1 = Buffer.from(s1.toLowerCase(), "hex");
  const b2 = Buffer.from(s2.toLowerCase(), "hex");
  return b1.length === b2.length && crypto.timingSafeEqual(b1, b2);
}

function parseVerifyCmdTokens(cmdStr) {
  const tokens = [];
  let cur = "";
  let quote = null;
  let hasToken = false;
  for (let i = 0; i < cmdStr.length; i++) {
    const ch = cmdStr[i];
    if (quote) {
      if (ch === quote) {
        quote = null;
      } else if (quote === '"' && ch === "\\" && i + 1 < cmdStr.length && (cmdStr[i + 1] === '"' || cmdStr[i + 1] === "\\")) {
        cur += cmdStr[++i];
      } else {
        cur += ch;
      }
      hasToken = true;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
      hasToken = true;
    } else if (/\s/.test(ch)) {
      if (hasToken) {
        tokens.push(cur);
        cur = "";
        hasToken = false;
      }
    } else {
      cur += ch;
      hasToken = true;
    }
  }
  if (quote) return { error: "unterminated quote in verify_cmd" };
  if (hasToken) tokens.push(cur);
  if (tokens.length === 0 || !tokens[0]) return { error: "empty verify_cmd" };
  return { tokens };
}

function resolveExecutablePathOnly(exe, cwd) {
  if (exe.includes("/") || exe.includes("\\")) {
    const abs = path.isAbsolute(exe) ? exe : path.resolve(cwd, exe);
    if (!fs.existsSync(abs) || !fs.statSync(abs).isFile()) {
      return { error: `executable not found: ${exe}`, code: "VERIFY_CMD_NOT_FOUND" };
    }
    return { exe: abs };
  }
  const pathEntries = String(process.env.PATH || "").split(path.delimiter).filter(Boolean);
  const exts = process.platform === "win32"
    ? (path.extname(exe) ? [""] : String(process.env.PATHEXT || ".EXE;.CMD;.BAT;.COM").split(";").filter(Boolean))
    : [""];
  const cwdResolved = path.resolve(cwd);
  for (const dir of pathEntries) {
    let dirResolved;
    try {
      dirResolved = path.resolve(dir);
    } catch {
      continue;
    }
    // Never load bare command names from cwd or inside cwd (blocks Win32 CWD binary hijacking)
    if (isSubpathOrSame(cwdResolved, dirResolved) || isSubpathOrSame(dirResolved, cwdResolved)) {
      if (dirResolved.toLowerCase() === cwdResolved.toLowerCase()) continue;
    }
    for (const ext of exts) {
      const cand = path.join(dirResolved, ext && !exe.toLowerCase().endsWith(ext.toLowerCase()) ? `${exe}${ext}` : exe);
      try {
        if (fs.existsSync(cand) && fs.statSync(cand).isFile()) {
          return { exe: cand };
        }
      } catch {}
    }
  }
  return { error: `bare command '${exe}' not found on safe PATH`, code: "VERIFY_CMD_NOT_FOUND" };
}

function runSafeVerifyCmd(verifyCmd, cwd) {
  let exe;
  let cmdArgs;
  if (Array.isArray(verifyCmd)) {
    if (verifyCmd.length === 0 || !verifyCmd.every((x) => typeof x === "string" && x.length > 0)) {
      return { ok: false, code: "VERIFY_CMD_INVALID", detail: "verify_cmd array must contain non-empty strings" };
    }
    exe = verifyCmd[0];
    cmdArgs = verifyCmd.slice(1);
  } else if (typeof verifyCmd === "string") {
    if (/[&|;<>`\r\n]|\$\(/.test(verifyCmd)) {
      return { ok: false, code: "VERIFY_CMD_UNSAFE_SHELL", detail: "shell metacharacters (&, |, ;, <, >, `, $() ) are forbidden in verify_cmd" };
    }
    const parsed = parseVerifyCmdTokens(verifyCmd.trim());
    if (parsed.error) {
      return { ok: false, code: "VERIFY_CMD_INVALID", detail: parsed.error };
    }
    [exe, ...cmdArgs] = parsed.tokens;
  } else {
    return { ok: false, code: "VERIFY_CMD_INVALID", detail: "verify_cmd must be a string or string[]" };
  }

  const resolved = resolveExecutablePathOnly(exe, cwd);
  if (resolved.error) {
    return { ok: false, code: resolved.code, detail: resolved.error };
  }

  const vr = spawnSync(resolved.exe, cmdArgs, {
    shell: false,
    cwd,
    encoding: "utf8",
    timeout: 60000,
    windowsHide: true
  });
  if (vr.error) {
    return { ok: false, code: "VERIFY_CMD_FAIL", detail: vr.error.message };
  }
  return { ok: vr.status === 0, code: vr.status === 0 ? undefined : "VERIFY_CMD_FAIL", status: vr.status ?? 1, exe: resolved.exe };
}

function verifyGoalManifest(manifestDir, data, requireSeal, strictMode = false) {
  const mPath = manifestFilePath(manifestDir, data.pipeline);
  if (!fs.existsSync(mPath)) {
    if (requireSeal) {
      return { ok: false, code: "GOAL_UNSEALED", detail: `missing sealed manifest (${mPath})` };
    }
    return { ok: true, sealed: false };
  }
  let manifest;
  try {
    manifest = JSON.parse(fs.readFileSync(mPath, "utf8"));
  } catch (err) {
    return { ok: false, code: "GOAL_MANIFEST_INVALID", detail: `unreadable manifest: ${err.message}` };
  }
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest) || manifest.schema !== "effturbocache-goal-manifest/1" || String(manifest.pipeline || "") !== String(data.pipeline || "")) {
    return { ok: false, code: "GOAL_MANIFEST_INVALID", detail: "manifest schema or pipeline mismatch" };
  }
  const secret = process.env.EFFTURBO_WAIVER_SECRET;
  if (manifest.hmac_sha256 && !secret) {
    return { ok: false, code: "GOAL_SECRET_REQUIRED", detail: "manifest carries hmac_sha256 but EFFTURBO_WAIVER_SECRET is unset" };
  }
  if (strictMode && !secret) {
    return { ok: false, code: "GOAL_SECRET_REQUIRED", detail: "EFFTURBO_WAIVER_SECRET is required for sealed manifests under --strict" };
  }
  if (secret) {
    const wantHmac = computeManifestHmac(manifest, secret);
    if (!timingSafeHexEqual(manifest.hmac_sha256, wantHmac)) {
      return { ok: false, code: "GOAL_HMAC_INVALID", detail: "manifest HMAC mismatch" };
    }
  }
  const wantSha = computeGoalManifestSha256(data);
  if (String(manifest.goal_sha256 || "").toLowerCase() !== wantSha) {
    return { ok: false, code: "GOAL_MANIFEST_MISMATCH", detail: "GOAL.json requirements/verify_cmd modified after seal-goal" };
  }
  return { ok: true, sealed: true, path: mPath };
}

function verifyExternalWaiver(waiverDir, pipeline, req, strictMode = false) {
  const rPath = waiverFilePath(waiverDir, pipeline, req.id);
  if (!fs.existsSync(rPath)) {
    return { ok: false, code: "WAIVER_UNVERIFIED", detail: `missing external receipt (${rPath})` };
  }
  let receipt;
  try {
    receipt = JSON.parse(fs.readFileSync(rPath, "utf8"));
  } catch (err) {
    return { ok: false, code: "WAIVER_UNVERIFIED", detail: `unreadable receipt: ${err.message}` };
  }
  if (
    !receipt ||
    typeof receipt !== "object" ||
    Array.isArray(receipt) ||
    receipt.schema !== "effturbocache-waiver/1" ||
    typeof receipt.pipeline !== "string" ||
    receipt.pipeline !== String(pipeline || "") ||
    typeof receipt.req_id !== "string" ||
    receipt.req_id !== String(req.id || "") ||
    typeof receipt.operator !== "string" ||
    !receipt.operator.trim() ||
    typeof receipt.reason !== "string" ||
    !receipt.reason.trim()
  ) {
    return { ok: false, code: "WAIVER_UNVERIFIED", detail: "receipt schema or identity mismatch" };
  }
  const wantSha = computeReqSha256(pipeline, req);
  if (String(receipt.req_sha256 || "").toLowerCase() !== wantSha) {
    return { ok: false, code: "WAIVER_HASH_MISMATCH", detail: "requirement changed after waiver was issued" };
  }
  const secret = process.env.EFFTURBO_WAIVER_SECRET;
  if (receipt.hmac_sha256 && !secret) {
    return { ok: false, code: "WAIVER_SECRET_REQUIRED", detail: "receipt carries hmac_sha256 but EFFTURBO_WAIVER_SECRET is unset" };
  }
  if (strictMode && !secret) {
    return { ok: false, code: "WAIVER_SECRET_REQUIRED", detail: "EFFTURBO_WAIVER_SECRET is required under --strict" };
  }
  if (secret) {
    const wantHmac = computeWaiverHmac(receipt, secret);
    if (!timingSafeHexEqual(receipt.hmac_sha256, wantHmac)) {
      return { ok: false, code: "WAIVER_HMAC_INVALID", detail: "HMAC verification failed against EFFTURBO_WAIVER_SECRET" };
    }
  }
  return { ok: true, receipt, path: rPath };
}

function loadValidGoalFile(full) {
  let data;
  try {
    data = JSON.parse(fs.readFileSync(full, "utf8"));
  } catch (err) {
    return { error: `GOAL INVALID (${full}): ${err.message} | ship_lock=LOCKED` };
  }
  if (
    !data ||
    typeof data !== "object" ||
    Array.isArray(data) ||
    data.schema !== "agentops-goal/1" ||
    typeof data.pipeline !== "string" ||
    !data.pipeline.trim() ||
    !Array.isArray(data.requirements) ||
    data.requirements.length === 0
  ) {
    return { error: `GOAL SCHEMA ERROR (${full}): expected schema=agentops-goal/1 with non-empty string pipeline and >=1 requirements | ship_lock=LOCKED` };
  }
  return { data };
}

function cmdSealGoal(argv = []) {
  const { pos, flags } = parseFlags(argv);
  const target = pos[0];
  if (!target) {
    console.error("Usage: effturbocache seal-goal <path-to-goal.json> [--manifest-dir <dir>]");
    process.exit(2);
  }
  const full = path.resolve(target);
  const loaded = loadValidGoalFile(full);
  if (loaded.error) {
    console.error(loaded.error);
    process.exit(2);
  }
  const data = loaded.data;
  const manifestDir = defaultManifestDir(flags);
  const manifest = {
    schema: "effturbocache-goal-manifest/1",
    pipeline: data.pipeline,
    goal_sha256: computeGoalManifestSha256(data),
    sealed_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z")
  };
  if (process.env.EFFTURBO_WAIVER_SECRET) {
    manifest.hmac_sha256 = computeManifestHmac(manifest, process.env.EFFTURBO_WAIVER_SECRET);
  }
  fs.mkdirSync(manifestDir, { recursive: true });
  const outPath = manifestFilePath(manifestDir, data.pipeline);
  fs.writeFileSync(outPath, JSON.stringify(manifest, null, 2) + "\n", "utf8");
  console.log(`GOAL SEALED | pipeline=${manifest.pipeline} | sha=${manifest.goal_sha256.slice(0, 12)} | hmac=${Boolean(manifest.hmac_sha256)} | path=${outPath}`);
  process.exit(0);
}

function cmdWaive(argv = []) {
  const { pos, flags } = parseFlags(argv);
  const target = pos[0];
  const reqId = typeof flags.req === "string" ? flags.req.trim() : "";
  const operator = typeof flags.operator === "string" ? flags.operator.trim() : "";
  const reason = typeof flags.reason === "string" ? flags.reason.trim() : "";
  if (!target || !reqId || !operator || !reason) {
    console.error('Usage: effturbocache waive <goal.json> --req <REQ-ID> --operator <name> --reason "<why>" [--waiver-dir <dir>]');
    process.exit(2);
  }
  const full = path.resolve(target);
  const loaded = loadValidGoalFile(full);
  if (loaded.error) {
    console.error(loaded.error);
    process.exit(2);
  }
  const data = loaded.data;
  const matches = data.requirements.filter((r) => r && typeof r === "object" && typeof r.id === "string" && r.id.trim().toUpperCase() === reqId.toUpperCase());
  if (matches.length > 1) {
    console.error(`DUPLICATE_REQ_ID: requirement '${reqId}' appears multiple times in ${full}`);
    process.exit(2);
  }
  const req = matches[0];
  if (!req) {
    console.error(`WAIVER ERROR: requirement '${reqId}' not found in ${full}`);
    process.exit(2);
  }
  const waiverDir = defaultWaiverDir(flags);
  const receipt = {
    schema: "effturbocache-waiver/1",
    pipeline: data.pipeline,
    req_id: reqId,
    req_sha256: computeReqSha256(data.pipeline, req),
    operator,
    reason,
    issued_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z")
  };
  if (process.env.EFFTURBO_WAIVER_SECRET) {
    receipt.hmac_sha256 = computeWaiverHmac(receipt, process.env.EFFTURBO_WAIVER_SECRET);
  }
  fs.mkdirSync(waiverDir, { recursive: true });
  const outPath = waiverFilePath(waiverDir, data.pipeline, reqId);
  fs.writeFileSync(outPath, JSON.stringify(receipt, null, 2) + "\n", "utf8");
  console.log(`WAIVER ISSUED | pipeline=${receipt.pipeline} | req=${reqId} | operator=${operator} | sha=${receipt.req_sha256.slice(0, 12)} | path=${outPath}`);
  process.exit(0);
}

function cmdCheckGoal(argv) {
  const { pos, flags } = parseFlags(argv);
  const runVerify = Boolean(flags.verify);
  const strict = Boolean(flags.strict);
  const requireSeal = Boolean(flags["require-seal"]);
  const mode = getModeState();
  // In --strict mode, OFF mode / mode.json can NEVER bypass the ship gate.
  if (!mode.enabled && !flags.force && !strict) {
    console.log(`EFFTURBO_MODE=OFF | SHIP_LOCK_BYPASSED (check-goal; source=${mode.source}; pass --force to enforce or --allow-bypass to exit 0)`);
    process.exit(flags["allow-bypass"] ? 0 : 3);
  }
  const waiverDir = defaultWaiverDir(flags);
  const manifestDir = defaultManifestDir(flags);
  const target = pos[0];
  if (!target) {
    console.error("Usage: effturbocache check-goal <path-to-goal.json> [--verify] [--strict] [--waiver-dir <dir>] [--manifest-dir <dir>] [--require-seal] [--force] [--allow-bypass]");
    process.exit(2);
  }
  const full = path.resolve(target);
  if (strict && (isSubpathOrSame(path.dirname(full), waiverDir) || isSubpathOrSame(process.cwd(), waiverDir))) {
    console.error(`WAIVER_DIR_UNTRUSTED (${waiverDir}): --waiver-dir cannot reside inside the workspace under --strict | ship_lock=LOCKED`);
    process.exit(2);
  }
  if (strict && (isSubpathOrSame(path.dirname(full), manifestDir) || isSubpathOrSame(process.cwd(), manifestDir))) {
    console.error(`MANIFEST_DIR_UNTRUSTED (${manifestDir}): --manifest-dir cannot reside inside the workspace under --strict | ship_lock=LOCKED`);
    process.exit(2);
  }
  const loaded = loadValidGoalFile(full);
  if (loaded.error) {
    console.error(loaded.error);
    process.exit(2);
  }
  const data = loaded.data;

  const manifestCheck = verifyGoalManifest(manifestDir, data, requireSeal, strict);
  if (!manifestCheck.ok) {
    console.error(`GOAL ${data.pipeline} | ${manifestCheck.code}: ${manifestCheck.detail} | SHIP_LOCKED`);
    process.exit(2);
  }

  let machineVerified = 0;
  let declared = 0;
  let waived = 0;
  let failed = 0;
  let pending = 0;
  const openItems = [];
  const seenIds = new Set();
  for (const r of data.requirements) {
    if (!r || typeof r !== "object" || Array.isArray(r) || typeof r.id !== "string" || !r.id.trim()) {
      failed++;
      openItems.push("UNKNOWN(INVALID_REQ_ENTRY)");
      continue;
    }
    const reqId = r.id.trim();
    const normId = reqId.toUpperCase();
    if (seenIds.has(normId)) {
      failed++;
      openItems.push(`${reqId}(DUPLICATE_REQ_ID)`);
      continue;
    }
    seenIds.add(normId);
    if (r.status !== undefined && typeof r.status !== "string") {
      failed++;
      openItems.push(`${reqId}(INVALID_STATUS_TYPE)`);
      continue;
    }
    const st = String(r.status || "PENDING").trim().toUpperCase();
    const evValidType = r.evidence === undefined || typeof r.evidence === "string";
    if (!evValidType) {
      failed++;
      openItems.push(`${reqId}(INVALID_EVIDENCE_TYPE)`);
      continue;
    }
    const hasEvidence = typeof r.evidence === "string" && r.evidence.trim().length > 0;
    const hasVerifyCmd = Array.isArray(r.verify_cmd) || (typeof r.verify_cmd === "string" && r.verify_cmd.trim().length > 0);

    if (st === "WAIVED_BY_OPERATOR") {
      const wv = verifyExternalWaiver(waiverDir, data.pipeline, r, strict);
      if (wv.ok) {
        waived++;
      } else {
        failed++;
        openItems.push(`${reqId}(${wv.code})`);
      }
      continue;
    }

    let ranAndPassed = false;
    if (runVerify && hasVerifyCmd) {
      const vr = runSafeVerifyCmd(r.verify_cmd, path.dirname(full));
      if (vr.ok) {
        console.log(`[VERIFY PASS] ${reqId}: ${Array.isArray(r.verify_cmd) ? r.verify_cmd.join(" ") : r.verify_cmd}`);
        ranAndPassed = true;
      } else {
        console.log(`[VERIFY FAIL ${vr.code}${vr.status !== undefined ? ` exit=${vr.status}` : ""}] ${reqId}: ${vr.detail || r.verify_cmd}`);
        failed++;
        openItems.push(`${reqId}(${vr.code})`);
        continue;
      }
    }

    if (st === "VERIFIED") {
      if (!hasEvidence) {
        failed++;
        openItems.push(`${reqId}(UNVERIFIED_NO_EVIDENCE)`);
      } else if (ranAndPassed) {
        machineVerified++;
      } else if (strict) {
        failed++;
        openItems.push(`${reqId}(UNVERIFIED_DECLARATION_ONLY)`);
      } else {
        declared++;
      }
    } else if (st === "FAILED_VERIFY") {
      failed++;
      openItems.push(`${reqId}(FAILED_VERIFY)`);
    } else {
      pending++;
      openItems.push(`${reqId}(${st})`);
    }
  }
  const total = data.requirements.length;
  const satisfied = machineVerified + declared + waived;
  const locked = pending > 0 || failed > 0;
  console.log(`GOAL ${data.pipeline} | REQS: ${satisfied}/${total} VERIFIED (machine=${machineVerified}, declared=${declared}, waived=${waived}${manifestCheck.sealed ? ", sealed=true" : ""}) | ${locked ? "SHIP_LOCKED" : "GOAL_MET"}`);
  if (openItems.length) {
    console.log(`OPEN: ${openItems.join(", ")}`);
  }
  process.exit(locked ? 2 : 0);
}

function procIdentityKey(p) {
  return `${p.pid}:${p.start || ""}`;
}

function listLinuxProcProcesses(rx) {
  const out = [];
  let entries;
  try {
    entries = fs.readdirSync("/proc");
  } catch {
    return null;
  }
  for (const ent of entries) {
    if (!/^\d+$/.test(ent)) continue;
    const pid = Number(ent);
    if (pid === process.pid) continue;
    try {
      const stat = fs.readFileSync(`/proc/${ent}/stat`, "utf8");
      const openParen = stat.indexOf("(");
      const closeParen = stat.lastIndexOf(")");
      if (openParen < 0 || closeParen <= openParen) continue;
      const name = stat.slice(openParen + 1, closeParen);
      const rest = stat.slice(closeParen + 2).trim().split(/\s+/);
      if (rest.length < 20) continue;
      const ppid = Number(rest[1]);
      const start = String(rest[19] || "");
      if (ppid === process.pid) continue;
      let cmd = name;
      try {
        const rawCmd = fs.readFileSync(`/proc/${ent}/cmdline`);
        const decoded = rawCmd.toString("utf8").replace(/\0+/g, " ").trim();
        if (decoded) cmd = decoded;
      } catch {}
      if (cmd.includes("effturbocache.mjs") && cmd.includes("proc-audit")) continue;
      if (!rx.test(name) && !rx.test(cmd)) continue;
      out.push({ pid, ppid, start, name, cmd });
    } catch {}
  }
  return out;
}

function listCandidateProcesses() {
  if (process.platform === "win32") {
    const ps = `$self = $PID; $caller = ${process.pid}; $rx = '^(node|python|pythonw|cloudflared|uvicorn|vite|chromium|msedge|chrome|cargo|java)\\.exe$'; @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $self -and $_.ProcessId -ne $caller -and $_.ParentProcessId -ne $self -and $_.Name -match $rx } | ForEach-Object { $st = if ($_.CreationDate) { [string]$_.CreationDate.ToUniversalTime().Ticks } else { '' }; [pscustomobject]@{ pid = [int]$_.ProcessId; ppid = [int]$_.ParentProcessId; start = $st; name = [string]$_.Name; cmd = [string]$_.CommandLine } }) | ConvertTo-Json -Compress`;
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
  const rx = /\b(node|python|python3|uvicorn|vite|cloudflared|chromium|chrome|cargo|java)\b/;
  if (process.platform === "linux") {
    const nativeProcs = listLinuxProcProcesses(rx);
    if (nativeProcs !== null) return nativeProcs;
  }
  const psEnv = { ...process.env, LC_ALL: "C", LANG: "C" };
  let res = spawnSync("ps", ["-eo", "pid=,ppid=,lstart=,comm=,args="], { encoding: "utf8", env: psEnv });
  const out = [];
  if (res.status === 0 && (res.stdout || "").trim()) {
    for (const line of (res.stdout || "").split("\n")) {
      const m = line.trim().match(/^(\d+)\s+(\d+)\s+([A-Za-z]{3}\s+[A-Za-z]{3}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2}\s+\d{4})\s+(\S+)\s*(.*)$/);
      if (!m) continue;
      const pid = Number(m[1]);
      const ppid = Number(m[2]);
      const start = m[3].replace(/\s+/g, "_");
      const name = m[4];
      const cmd = m[5] || name;
      if (pid === process.pid || ppid === process.pid) continue;
      if (cmd.includes("effturbocache.mjs") && cmd.includes("proc-audit")) continue;
      if (!rx.test(name) && !rx.test(cmd)) continue;
      out.push({ pid, ppid, start, name, cmd });
    }
    return out;
  }
  res = spawnSync("ps", ["-eo", "pid=,ppid=,etime=,comm=,args="], { encoding: "utf8", env: psEnv });
  if (res.status !== 0) {
    throw new Error((res.stderr || res.stdout || "ps query failed").trim());
  }
  for (const line of (res.stdout || "").split("\n")) {
    const m = line.trim().match(/^(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s*(.*)$/);
    if (!m) continue;
    const pid = Number(m[1]);
    const ppid = Number(m[2]);
    const start = m[3];
    const name = m[4];
    const cmd = m[5] || name;
    if (pid === process.pid || ppid === process.pid) continue;
    if (cmd.includes("effturbocache.mjs") && cmd.includes("proc-audit")) continue;
    if (!rx.test(name) && !rx.test(cmd)) continue;
    out.push({ pid, ppid, start, name, cmd });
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
      schema: "effturbocache-proc-baseline/2",
      captured_utc: new Date().toISOString().replace(/\.\d{3}Z$/, "Z"),
      platform: process.platform,
      scope: scope || null,
      identities: procs.map(procIdentityKey),
      pids: procs.map((p) => p.pid)
    };
    fs.writeFileSync(outPath, JSON.stringify(payload, null, 2) + "\n", "utf8");
    console.log(`PROC-AUDIT BASELINE SAVED | path=${outPath} | count=${procs.length}`);
    process.exit(0);
  }
  if (flags.diff) {
    const basePath = path.resolve(String(flags.diff));
    const base = JSON.parse(fs.readFileSync(basePath, "utf8"));
    const useIdentities = Array.isArray(base.identities);
    const known = new Set(useIdentities ? base.identities.map(String) : (Array.isArray(base.pids) ? base.pids.map(Number) : []));
    const spawned = procs.filter((p) => (useIdentities ? !known.has(procIdentityKey(p)) : !known.has(p.pid)));
    if (spawned.length === 0) {
      console.log(`PROC-AUDIT CLEAN | new=0 | baseline=${known.size}`);
      process.exit(0);
    }
    for (const p of spawned) {
      console.log(`ORPHAN pid=${p.pid} start=${p.start || "unknown"} ppid=${p.ppid} name=${p.name} cmd=${(p.cmd || "").slice(0, 160)}`);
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
else if (sub === "seal-goal") cmdSealGoal(rest);
else if (sub === "check-goal") cmdCheckGoal(rest);
else if (sub === "waive") cmdWaive(rest);
else if (sub === "proc-audit") cmdProcAudit(rest);
else if (sub === "mcp-mem") cmdMcpMem();
else if (sub === "doctor") cmdDoctor();
else {
  console.error(`Unknown subcommand: ${sub}`);
  printHelp();
  process.exit(2);
}
