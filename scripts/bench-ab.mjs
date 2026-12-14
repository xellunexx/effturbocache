#!/usr/bin/env node
/**
 * Reproducible Offline Same-Task A/B Benchmark for EffTurboCache.
 * Runs the exact same 15-file / 40-test billing-ledger task twice on fresh temp git repos:
 *   Arm A (EFFTURBO_MODE=off): full-repo reads, full-suite test runs, no pre-flight trap scan, no goal/proc gates.
 *   Arm B (EFFTURBO_MODE=on):  CODEMAP + targeted line slices, pre-flight trap scan, Tier 0/1/2 funnel,
 *                              GOAL.json --verify ship-lock, and proc-audit --baseline/--diff.
 */

import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { pathToFileURL, fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const FIXTURE_DIR = path.join(ROOT, "bench", "fixture-ledger");
const CLI = path.join(ROOT, "bin", "effturbocache.mjs");
const TURBO_WARM = path.join(ROOT, "skills", "fast-tests", "templates", "run-turbo-warm.mjs");

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--json" && argv[i + 1]) {
      out.json = argv[++i];
    }
  }
  return out;
}

function listAllFiles(dir, acc = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name === ".git" || e.name === "node_modules") continue;
    const full = path.join(dir, e.name);
    if (e.isDirectory()) listAllFiles(full, acc);
    else if (e.isFile() && (full.endsWith(".mjs") || full.endsWith(".json"))) acc.push(full);
  }
  return acc.sort();
}

function initGitSandbox(destDir) {
  fs.cpSync(FIXTURE_DIR, destDir, { recursive: true });
  for (const args of [
    ["init", "-q"],
    ["config", "user.name", "bench-ab"],
    ["config", "user.email", "bench-ab@example.invalid"],
    ["config", "commit.gpgsign", "false"],
    ["add", "-A"],
    ["commit", "-q", "-m", "baseline fixture"]
  ]) {
    execFileSync("git", args, { cwd: destDir, stdio: "pipe", windowsHide: true });
  }
}

function readSliceAround(filePath, needle, radius = 18) {
  const lines = fs.readFileSync(filePath, "utf8").split(/\r?\n/);
  let hit = lines.findIndex((l) => l.includes(needle));
  if (hit < 0) hit = 0;
  const start = Math.max(0, hit - radius);
  const end = Math.min(lines.length, hit + radius + 1);
  return lines.slice(start, end).join("\n");
}

function applyTaxFix(repo) {
  const p = path.join(repo, "src", "domain", "tax.mjs");
  const txt = fs.readFileSync(p, "utf8");
  const next = txt.replace(
    "return subtotalCents > HIGH_TIER_THRESHOLD_CENTS ? table.high : table.standard;",
    "return subtotalCents >= HIGH_TIER_THRESHOLD_CENTS ? table.high : table.standard;"
  );
  assert.notEqual(next, txt, "tax.mjs replacement failed");
  fs.writeFileSync(p, next, "utf8");
}

function applyEndpointFeature(repo) {
  const repPath = path.join(repo, "src", "routes", "reports.mjs");
  const repTxt = fs.readFileSync(repPath, "utf8");
  fs.writeFileSync(
    repPath,
    repTxt.trimEnd() +
      `\n\nexport function getTaxSummaryReport(db, query = {}) {\n  const reg = query.region ? String(query.region).toUpperCase() : null;\n  const items = reg ? db.invoices.filter((i) => i.region === reg) : db.invoices;\n  const subtotalCents = sumCents(items.map((i) => i.subtotal_cents));\n  const taxCents = sumCents(items.map((i) => i.tax_cents));\n  return {\n    region: reg,\n    count: items.length,\n    subtotal_cents: subtotalCents,\n    tax_cents: taxCents,\n    grand_total_cents: subtotalCents + taxCents\n  };\n}\n`,
    "utf8"
  );

  const srvPath = path.join(repo, "src", "server.mjs");
  let srvTxt = fs.readFileSync(srvPath, "utf8");
  srvTxt = srvTxt
    .replace(
      "import { getRevenueReport } from './routes/reports.mjs';",
      "import { getRevenueReport, getTaxSummaryReport } from './routes/reports.mjs';"
    )
    .replace(
      "  'GET /api/v1/reports/revenue': 'getRevenueReport'",
      "  'GET /api/v1/reports/revenue': 'getRevenueReport',\n  'GET /api/v1/reports/tax-summary': 'getTaxSummaryReport'"
    )
    .replace(
      "      if (req.method === 'GET' && u.pathname === '/api/v1/reports/revenue') {\n        return sendJson(res, 200, getRevenueReport(db, q));\n      }",
      "      if (req.method === 'GET' && u.pathname === '/api/v1/reports/revenue') {\n        return sendJson(res, 200, getRevenueReport(db, q));\n      }\n      if (req.method === 'GET' && u.pathname === '/api/v1/reports/tax-summary') {\n        return sendJson(res, 200, getTaxSummaryReport(db, q));\n      }"
    );
  fs.writeFileSync(srvPath, srvTxt, "utf8");
}

function applyTestUpdates(repo) {
  const trapPath = path.join(repo, "test", "integration", "contract-trap.test.mjs");
  const trapTxt = fs.readFileSync(trapPath, "utf8");
  fs.writeFileSync(trapPath, trapTxt.replace("assert.equal(Object.keys(ROUTES).length, 6);", "assert.equal(Object.keys(ROUTES).length, 7);"), "utf8");

  const apiPath = path.join(repo, "test", "integration", "api.test.mjs");
  const apiTxt = fs.readFileSync(apiPath, "utf8");
  fs.writeFileSync(
    apiPath,
    apiTxt.trimEnd() +
      `\n\ntest('GET /api/v1/reports/tax-summary aggregates totals by region', async () => {\n  const allRes = await fetch(\`\${baseUrl}/api/v1/reports/tax-summary\`);\n  assert.equal(allRes.status, 200);\n  const all = await allRes.json();\n  assert.equal(all.count, 2);\n  assert.equal(all.grand_total_cents, all.subtotal_cents + all.tax_cents);\n\n  const deRes = await fetch(\`\${baseUrl}/api/v1/reports/tax-summary?region=DE\`);\n  assert.equal(deRes.status, 200);\n  const de = await deRes.json();\n  assert.equal(de.region, 'DE');\n  assert.equal(de.count, 1);\n});\n`,
    "utf8"
  );
}

function runNodeTests(cwd, files) {
  const t0 = performance.now();
  const r = spawnSync(process.execPath, ["--test", ...files], { cwd, encoding: "utf8", windowsHide: true });
  return { status: r.status ?? 1, wallMs: performance.now() - t0, stdout: r.stdout || "", stderr: r.stderr || "" };
}

function runTurbo(cwd, extraArgs, extraEnv = {}) {
  const t0 = performance.now();
  const r = spawnSync(process.execPath, [TURBO_WARM, ...extraArgs], {
    cwd,
    encoding: "utf8",
    windowsHide: true,
    env: { ...process.env, ...extraEnv }
  });
  const wallMs = performance.now() - t0;
  const out = `${r.stdout || ""}\n${r.stderr || ""}`;
  const m = out.match(/TURBO-WARM:\s+mode=(\S+)\s+ran=(\d+)\s+skipped=(\d+)\s+total=(\d+)/);
  return {
    status: r.status ?? 1,
    wallMs,
    ran: m ? Number(m[2]) : null,
    skipped: m ? Number(m[3]) : null,
    total: m ? Number(m[4]) : null,
    out
  };
}

async function verifyHttpEndpoint(repo) {
  const srvMod = await import(pathToFileURL(path.join(repo, "src", "server.mjs")).href + `?t=${Date.now()}`);
  const { server } = srvMod.createLedgerServer();
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  try {
    const port = server.address().port;
    const res = await fetch(`http://127.0.0.1:${port}/api/v1/reports/tax-summary?region=DE`);
    assert.equal(res.status, 200);
    const json = await res.json();
    assert.equal(json.count, 1);
    assert.equal(json.grand_total_cents, json.subtotal_cents + json.tax_cents);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

const args = parseArgs(process.argv.slice(2));
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-ab-"));

try {
  const armOffRepo = path.join(tmpRoot, "arm-off");
  const armOnRepo = path.join(tmpRoot, "arm-on");
  initGitSandbox(armOffRepo);
  initGitSandbox(armOnRepo);

  const testFilesRel = listAllFiles(path.join(armOffRepo, "test")).map((f) => path.relative(armOffRepo, f).replace(/\\/g, "/"));
  assert.equal(testFilesRel.length, 10, "expected 10 fixture test files");

  // Confirm baseline reproduces 1 failing test cleanly
  const baseRun = runNodeTests(armOffRepo, testFilesRel);
  assert.notEqual(baseRun.status, 0, "baseline fixture must fail initially due to planted tax bug");

  // ---------------- ARM A: EFFTURBO_MODE=off ----------------
  const offStart = performance.now();
  const offAllFiles = listAllFiles(armOffRepo).filter((f) => f.endsWith(".mjs"));
  let offBytes = 0;
  for (const f of offAllFiles) offBytes += fs.statSync(f).size;

  // Cycle 1: tax fix -> full uncached test suite (10 files)
  applyTaxFix(armOffRepo);
  const offRun1 = runNodeTests(armOffRepo, testFilesRel);
  assert.equal(offRun1.status, 0);

  // Cycle 2: endpoint added without pre-flight trap scan -> surprise failure in contract-trap
  applyEndpointFeature(armOffRepo);
  const offRun2 = runNodeTests(armOffRepo, testFilesRel);
  assert.notEqual(offRun2.status, 0, "Arm A expected to hit unannounced route-count trap");

  // Cycle 3: resolve contract trap + add route test -> full uncached test suite
  applyTestUpdates(armOffRepo);
  const offRun3 = runNodeTests(armOffRepo, testFilesRel);
  assert.equal(offRun3.status, 0);
  await verifyHttpEndpoint(armOffRepo);

  const offMetrics = {
    mode: "OFF",
    discovery_files: offAllFiles.length,
    discovery_bytes: offBytes,
    est_discovery_tokens: Math.ceil(offBytes / 4),
    ambush_caught_preflight: false,
    surprise_failures: 1,
    test_file_runs: testFilesRel.length * 3,
    test_wall_ms: Number((offRun1.wallMs + offRun2.wallMs + offRun3.wallMs).toFixed(1)),
    total_wall_ms: Number((performance.now() - offStart).toFixed(1)),
    goal_verified: false,
    proc_audit_verified: false
  };

  // ---------------- ARM B: EFFTURBO_MODE=on ----------------
  const onStart = performance.now();
  const effHomeOn = path.join(tmpRoot, "eff-home-on");
  const baseProcFile = path.join(tmpRoot, "proc-baseline.json");
  const turboCache = path.join(tmpRoot, "turbo-cache.json");

  const procBase = spawnSync(process.execPath, [CLI, "proc-audit", "--baseline", baseProcFile, "--scope", "bench-ab-live-check"], {
    cwd: armOnRepo,
    encoding: "utf8",
    env: { ...process.env, EFFTURBO_HOME: effHomeOn, EFFTURBO_MODE: "on" }
  });
  assert.equal(procBase.status, 0, procBase.stderr);

  const codemapPath = path.join(tmpRoot, "CODEMAP.md");
  const cmRes = spawnSync(process.execPath, [CLI, "codemap", "--root", armOnRepo, "--out", codemapPath], {
    cwd: armOnRepo,
    encoding: "utf8",
    env: { ...process.env, EFFTURBO_HOME: effHomeOn, EFFTURBO_MODE: "on" }
  });
  assert.equal(cmRes.status, 0, cmRes.stderr);

  const sliceReads = [
    fs.readFileSync(codemapPath, "utf8"),
    readSliceAround(path.join(armOnRepo, "src", "domain", "tax.mjs"), "getTaxRate"),
    readSliceAround(path.join(armOnRepo, "src", "routes", "reports.mjs"), "getRevenueReport"),
    readSliceAround(path.join(armOnRepo, "src", "server.mjs"), "ROUTES"),
    readSliceAround(path.join(armOnRepo, "test", "integration", "contract-trap.test.mjs"), "ROUTES"),
    readSliceAround(path.join(armOnRepo, "test", "integration", "api.test.mjs"), "requestJson")
  ];
  const onBytes = sliceReads.reduce((acc, s) => acc + Buffer.byteLength(s, "utf8"), 0);

  // Pre-flight trap scan on test/ catches contract-trap.test.mjs BEFORE adding new route
  const preflightHits = testFilesRel.filter((rel) =>
    /Object\.keys\(\s*ROUTES\s*\)\.length/.test(fs.readFileSync(path.join(armOnRepo, rel), "utf8"))
  );
  assert.equal(preflightHits.length, 1);

  // Cycle 1: tax fix -> Tier 0 single test file
  applyTaxFix(armOnRepo);
  const onTier0 = runNodeTests(armOnRepo, ["test/unit/tax.test.mjs"]);
  assert.equal(onTier0.status, 0);

  // Cycle 2: endpoint + pre-authorized trap fix + integration test -> Tier 1 --impacted
  applyEndpointFeature(armOnRepo);
  applyTestUpdates(armOnRepo);
  const onTier1 = runTurbo(armOnRepo, ["--impacted"], { TURBO_CACHE_FILE: turboCache });
  assert.equal(onTier1.status, 0, onTier1.out);
  assert.ok(onTier1.ran >= 1 && onTier1.ran < testFilesRel.length, `expected impacted subset, ran=${onTier1.ran}`);

  // Closeout: Tier 2 full verify once + GOAL.json --verify + proc-audit --diff
  const onTier2 = runTurbo(armOnRepo, ["--full"], { TURBO_CACHE_FILE: turboCache, TURBO_NO_CACHE: "1" });
  assert.equal(onTier2.status, 0, onTier2.out);
  await verifyHttpEndpoint(armOnRepo);

  const goalPath = path.join(armOnRepo, "bench-ab.goal.json");
  const goalDoc = {
    schema: "agentops-goal/1",
    pipeline: "bench-ab-ledger",
    project: "fixture-ledger",
    human_outcome: "Fix tax threshold bug, add /api/v1/reports/tax-summary, pass full suite cleanly.",
    distilled_by: "client_spec",
    updated_utc: "2026-12-14T00:00:00Z",
    requirements: [
      {
        id: "REQ-01",
        title: "Inclusive >=100000 tax threshold passes unit tests",
        source: "bench/TASK.md#1",
        acceptance_check: "node --test test/unit/tax.test.mjs",
        owner_turn: "t1",
        status: "VERIFIED",
        evidence: "tax.test.mjs PASS",
        verify_cmd: `"${process.execPath}" --test test/unit/tax.test.mjs`
      },
      {
        id: "REQ-02",
        title: "Tax summary route & contract tests pass",
        source: "bench/TASK.md#2-3",
        acceptance_check: "node --test test/integration/*.test.mjs",
        owner_turn: "t1",
        status: "VERIFIED",
        evidence: "api.test.mjs + contract-trap.test.mjs PASS",
        verify_cmd: `"${process.execPath}" --test test/integration/api.test.mjs test/integration/contract-trap.test.mjs`
      }
    ]
  };
  fs.writeFileSync(goalPath, JSON.stringify(goalDoc, null, 2) + "\n", "utf8");
  const goalChk = spawnSync(process.execPath, [CLI, "check-goal", goalPath, "--verify", "--strict"], {
    cwd: armOnRepo,
    encoding: "utf8",
    env: { ...process.env, EFFTURBO_HOME: effHomeOn, EFFTURBO_MODE: "on" }
  });
  assert.equal(goalChk.status, 0, goalChk.stdout + goalChk.stderr);

  const procDiff = spawnSync(process.execPath, [CLI, "proc-audit", "--diff", baseProcFile, "--scope", "bench-ab-live-check"], {
    cwd: armOnRepo,
    encoding: "utf8",
    env: { ...process.env, EFFTURBO_HOME: effHomeOn, EFFTURBO_MODE: "on" }
  });
  assert.equal(procDiff.status, 0, procDiff.stdout + procDiff.stderr);

  const onMetrics = {
    mode: "ON",
    discovery_files: sliceReads.length,
    discovery_bytes: onBytes,
    est_discovery_tokens: Math.ceil(onBytes / 4),
    ambush_caught_preflight: true,
    surprise_failures: 0,
    test_file_runs: 1 + (onTier1.ran ?? 0) + (onTier2.ran ?? testFilesRel.length),
    test_wall_ms: Number((onTier0.wallMs + onTier1.wallMs + onTier2.wallMs).toFixed(1)),
    total_wall_ms: Number((performance.now() - onStart).toFixed(1)),
    goal_verified: true,
    proc_audit_verified: true
  };

  const pct = (a, b) => (((b - a) / a) * 100).toFixed(1) + "%";
  const summary = {
    schema: "effturbocache-ab/1",
    fixture: "bench/fixture-ledger (15 src files, 10 test files / 40 baseline tests)",
    arm_off: offMetrics,
    arm_on: onMetrics,
    deltas: {
      discovery_bytes_pct: pct(offMetrics.discovery_bytes, onMetrics.discovery_bytes),
      discovery_files_pct: pct(offMetrics.discovery_files, onMetrics.discovery_files),
      test_file_runs_pct: pct(offMetrics.test_file_runs, onMetrics.test_file_runs),
      test_wall_ms_pct: pct(offMetrics.test_wall_ms, onMetrics.test_wall_ms)
    }
  };

  if (args.json) {
    const jOut = path.resolve(args.json);
    fs.mkdirSync(path.dirname(jOut), { recursive: true });
    fs.writeFileSync(jOut, JSON.stringify(summary, null, 2) + "\n", "utf8");
  }

  assert.ok(onMetrics.discovery_bytes < offMetrics.discovery_bytes, "Arm B must read fewer bytes");
  assert.ok(onMetrics.test_file_runs < offMetrics.test_file_runs, "Arm B must execute fewer test file runs");

  const totalDelta = pct(offMetrics.total_wall_ms, onMetrics.total_wall_ms);
  console.log("=== EffTurboCache Same-Task Reproducible A/B Benchmark (15 files / 40 baseline tests) ===");
  console.log("| Metric | Arm A (`EFFTURBO_MODE=off`) | Arm B (`EFFTURBO_MODE=on`) | Measured Delta |");
  console.log("|---|---:|---:|---:|");
  console.log(`| **Discovery Reads (files)** | ${offMetrics.discovery_files} | ${onMetrics.discovery_files} | ${summary.deltas.discovery_files_pct} |`);
  console.log(`| **Discovery Read Size** | ${offMetrics.discovery_bytes} B (~${offMetrics.est_discovery_tokens} est. bytes/4) | ${onMetrics.discovery_bytes} B (~${onMetrics.est_discovery_tokens} est. bytes/4) | **${summary.deltas.discovery_bytes_pct}** |`);
  console.log(`| **Pre-Flight Trap Caught** | false (hit surprise fail) | true (${preflightHits[0]}) | **0 surprise fails** |`);
  console.log(`| **Test File Executions** | ${offMetrics.test_file_runs} (3x full suite) | ${onMetrics.test_file_runs} (1 Tier0 + ${onTier1.ran} Tier1 + ${onTier2.ran} Tier2) | **${summary.deltas.test_file_runs_pct}** |`);
  console.log(`| **Test Wall-Clock (ms)** | ${offMetrics.test_wall_ms} ms | ${onMetrics.test_wall_ms} ms | ${summary.deltas.test_wall_ms_pct} |`);
  console.log(`| **End-to-End Script Wall (ms)** | ${offMetrics.total_wall_ms} ms | ${onMetrics.total_wall_ms} ms | ${totalDelta} *(incl. codemap/proc-audit/check-goal)* |`);
  console.log(`| **Independent Ship & Hygiene Gates** | unverified | check-goal --verify --strict + proc-audit CLEAN | PASS |`);
  console.log("BENCH-AB PASS");
} finally {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
