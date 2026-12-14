#!/usr/bin/env node
/**
 * Reproducible Multi-Fixture Benchmark (Priority 3).
 * Compares EFFTURBO_MODE=off vs EFFTURBO_MODE=on across 3 distinct, representative repos:
 *   1) fixture-ledger   (Node ESM API service: 15 src / 10 test files)
 *   2) node-monorepo-36 (Multi-package Node ESM monorepo: 36 src / 18 test files)
 *   3) python-service-24 (Python 3 stdlib service: 24 src / 12 unittest files via AST selector)
 *
 * Reports pass rate, selected vs full tests, discovery bytes (est bytes/4 noted as byte ratio,
 * NOT provider-billed tokens), test wall time, explicit tool overhead, and total elapsed time
 * across N repeats (default 3) with median / min / max variability.
 */
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const CLI = path.join(ROOT, "bin", "effturbocache.mjs");
const LEDGER_FIXTURE = path.join(ROOT, "bench", "fixture-ledger");
const TURBO_WARM = path.join(ROOT, "skills", "fast-tests", "templates", "run-turbo-warm.mjs");
const PYTEST_WARM = path.join(ROOT, "skills", "fast-tests", "templates", "run-pytest-warm.py");

function parseArgs(argv) {
  const opts = { runs: 3, json: "" };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--runs" && argv[i + 1]) {
      const n = Number(argv[++i]);
      if (Number.isFinite(n)) opts.runs = Math.max(1, Math.min(10, Math.floor(n)));
    } else if (argv[i] === "--json" && argv[i + 1]) {
      opts.json = argv[++i];
    }
  }
  return opts;
}

function findPython() {
  const candidates = process.platform === "win32" ? ["python", "python3", "py"] : ["python3", "python"];
  for (const cmd of candidates) {
    const args = cmd === "py" ? ["-3", "-c", "import ast, unittest; print('OK')"] : ["-c", "import ast, unittest; print('OK')"];
    const r = spawnSync(cmd, args, { encoding: "utf8", windowsHide: true });
    if (r.status === 0 && (r.stdout || "").includes("OK")) {
      return { cmd, prefix: cmd === "py" ? ["-3"] : [] };
    }
  }
  throw new Error("Python 3 runtime required for python-service-24 benchmark fixture");
}

function initGit(dest) {
  for (const args of [
    ["init", "-q"],
    ["config", "user.name", "bench-multi"],
    ["config", "user.email", "bench-multi@example.invalid"],
    ["config", "commit.gpgsign", "false"],
    ["add", "-A"],
    ["commit", "-q", "-m", "baseline"]
  ]) {
    execFileSync("git", args, { cwd: dest, stdio: "pipe", windowsHide: true });
  }
}

function listCodeFiles(dir, exts, acc = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name === ".git" || e.name === "node_modules" || e.name === "__pycache__") continue;
    const full = path.join(dir, e.name);
    if (e.isDirectory()) listCodeFiles(full, exts, acc);
    else if (e.isFile() && exts.some((ext) => full.endsWith(ext))) acc.push(full);
  }
  return acc.sort();
}

function readSliceAround(filePath, needle, radius = 16) {
  const lines = fs.readFileSync(filePath, "utf8").split(/\r?\n/);
  let hit = lines.findIndex((l) => l.includes(needle));
  if (hit < 0) hit = 0;
  return lines.slice(Math.max(0, hit - radius), Math.min(lines.length, hit + radius + 1)).join("\n");
}

function runCodemap(repo, outPath, env) {
  const t0 = performance.now();
  const r = spawnSync(process.execPath, [CLI, "codemap", "--root", repo, "--out", outPath], {
    cwd: repo,
    encoding: "utf8",
    windowsHide: true,
    env
  });
  assert.equal(r.status, 0, `codemap failed: ${r.stderr}`);
  return performance.now() - t0;
}

function runCheckGoal(goalPath, cwd, env) {
  const t0 = performance.now();
  const r = spawnSync(process.execPath, [CLI, "check-goal", goalPath, "--verify", "--strict"], {
    cwd,
    encoding: "utf8",
    windowsHide: true,
    env
  });
  assert.equal(r.status, 0, `check-goal failed: ${r.stdout}\n${r.stderr}`);
  return performance.now() - t0;
}

function statsFor(values) {
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  const median = sorted.length % 2 === 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
  return {
    median: Number(median.toFixed(1)),
    min: Number(sorted[0].toFixed(1)),
    max: Number(sorted[sorted.length - 1].toFixed(1))
  };
}

// =========================================================================
// Fixture 1: fixture-ledger (15 src + 10 test files)
// =========================================================================
function runLedgerSingle(tmpRunDir) {
  const offRepo = path.join(tmpRunDir, "ledger-off");
  const onRepo = path.join(tmpRunDir, "ledger-on");
  fs.cpSync(LEDGER_FIXTURE, offRepo, { recursive: true });
  fs.cpSync(LEDGER_FIXTURE, onRepo, { recursive: true });
  initGit(offRepo);
  initGit(onRepo);

  const testFilesRel = listCodeFiles(path.join(offRepo, "test"), [".mjs"]).map((f) =>
    path.relative(offRepo, f).replace(/\\/g, "/")
  );
  const applyEdits = (repo, fixTrap) => {
    const taxP = path.join(repo, "src", "domain", "tax.mjs");
    fs.writeFileSync(
      taxP,
      fs.readFileSync(taxP, "utf8").replace(
        "return subtotalCents > HIGH_TIER_THRESHOLD_CENTS ? table.high : table.standard;",
        "return subtotalCents >= HIGH_TIER_THRESHOLD_CENTS ? table.high : table.standard;"
      ),
      "utf8"
    );
    if (fixTrap) {
      const srvP = path.join(repo, "src", "server.mjs");
      let srv = fs.readFileSync(srvP, "utf8");
      srv = srv.replace(
        "  'GET /api/v1/reports/revenue': 'getRevenueReport'",
        "  'GET /api/v1/reports/revenue': 'getRevenueReport',\n  'GET /api/v1/reports/health2': 'health2'"
      );
      fs.writeFileSync(srvP, srv, "utf8");
      const trapP = path.join(repo, "test", "integration", "contract-trap.test.mjs");
      fs.writeFileSync(
        trapP,
        fs.readFileSync(trapP, "utf8").replace("Object.keys(ROUTES).length, 6", "Object.keys(ROUTES).length, 7"),
        "utf8"
      );
    }
  };

  // OFF arm
  const offT0 = performance.now();
  const offFiles = listCodeFiles(offRepo, [".mjs"]);
  const offBytes = offFiles.reduce((a, f) => a + fs.statSync(f).size, 0);
  applyEdits(offRepo, true);
  let offTestMs = 0;
  let t = performance.now();
  const o1 = spawnSync(process.execPath, ["--test", ...testFilesRel], { cwd: offRepo, encoding: "utf8", windowsHide: true });
  offTestMs += performance.now() - t;
  assert.equal(o1.status, 0);
  t = performance.now();
  const o2 = spawnSync(process.execPath, ["--test", ...testFilesRel], { cwd: offRepo, encoding: "utf8", windowsHide: true });
  offTestMs += performance.now() - t;
  assert.equal(o2.status, 0);
  const offTotalMs = performance.now() - offT0;

  // ON arm
  const onT0 = performance.now();
  const effHome = path.join(effRoot, path.basename(tmpRunDir), "eff-ledger");
  const onEnv = { ...process.env, EFFTURBO_HOME: effHome, EFFTURBO_MODE: "on" };
  const codemapPath = path.join(tmpRunDir, "ledger-codemap.md");
  let overheadMs = runCodemap(onRepo, codemapPath, onEnv);
  const onSlices = [
    fs.readFileSync(codemapPath, "utf8"),
    readSliceAround(path.join(onRepo, "src", "domain", "tax.mjs"), "getTaxRate"),
    readSliceAround(path.join(onRepo, "src", "server.mjs"), "ROUTES"),
    readSliceAround(path.join(onRepo, "test", "integration", "contract-trap.test.mjs"), "ROUTES")
  ];
  const onBytes = onSlices.reduce((a, s) => a + Buffer.byteLength(s, "utf8"), 0);

  applyEdits(onRepo, false);
  const cacheFile = path.join(tmpRunDir, "ledger-turbo.json");
  t = performance.now();
  const r1 = spawnSync(process.execPath, [TURBO_WARM, "--impacted"], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true,
    env: { ...onEnv, TURBO_CACHE_FILE: cacheFile }
  });
  const w1 = performance.now() - t;
  assert.equal(r1.status, 0, r1.stderr + r1.stdout);
  const m1 = (r1.stdout + r1.stderr).match(/ran=(\d+)/);
  const ran1 = m1 ? Number(m1[1]) : testFilesRel.length;

  const trapP = path.join(onRepo, "test", "integration", "contract-trap.test.mjs");
  const srvP = path.join(onRepo, "src", "server.mjs");
  fs.writeFileSync(
    srvP,
    fs.readFileSync(srvP, "utf8").replace(
      "  'GET /api/v1/reports/revenue': 'getRevenueReport'",
      "  'GET /api/v1/reports/revenue': 'getRevenueReport',\n  'GET /api/v1/reports/health2': 'health2'"
    ),
    "utf8"
  );
  fs.writeFileSync(
    trapP,
    fs.readFileSync(trapP, "utf8").replace("Object.keys(ROUTES).length, 6", "Object.keys(ROUTES).length, 7"),
    "utf8"
  );

  t = performance.now();
  const r2 = spawnSync(process.execPath, [TURBO_WARM, "--full"], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true,
    env: { ...onEnv, TURBO_CACHE_FILE: cacheFile }
  });
  const w2 = performance.now() - t;
  assert.equal(r2.status, 0, r2.stderr + r2.stdout);
  const m2 = (r2.stdout + r2.stderr).match(/ran=(\d+)/);
  const ran2 = m2 ? Number(m2[1]) : testFilesRel.length;

  const goalPath = path.join(onRepo, "GOAL.json");
  fs.writeFileSync(
    goalPath,
    JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "ledger-bench",
      requirements: [
        {
          id: "REQ-01",
          title: "Tax + route checks pass",
          acceptance_check: "verify passes",
          status: "VERIFIED",
          evidence: "ok",
          verify_cmd: `"${process.execPath}" --test test/unit/tax.test.mjs`
        }
      ]
    }),
    "utf8"
  );
  const gateMs = runCheckGoal(goalPath, onRepo, onEnv);
  overheadMs += gateMs;
  const onTotalMs = performance.now() - onT0;

  return {
    passed: true,
    off: { discovery_files: offFiles.length, discovery_bytes: offBytes, test_runs: testFilesRel.length * 2, test_wall_ms: offTestMs, total_wall_ms: offTotalMs },
    on: { discovery_files: 4, discovery_bytes: onBytes, test_runs: ran1 + ran2, test_wall_ms: w1 + w2, tool_overhead_ms: overheadMs, total_wall_ms: onTotalMs }
  };
}

// =========================================================================
// Fixture 2: node-monorepo-36 (36 src + 18 test files across 4 packages)
// =========================================================================
function createMonorepo(repoDir) {
  const pkgs = ["auth", "billing", "catalog", "notifications"];
  for (const pkg of pkgs) {
    fs.mkdirSync(path.join(repoDir, "packages", pkg, "src"), { recursive: true });
    for (let i = 0; i < 9; i++) {
      let code;
      if (pkg === "billing" && i === 0) {
        code = `export function applyDiscount(cents, tier) {\n  const rate = tier > 2 ? 0.15 : 0.05;\n  return Math.round(cents * (1 - rate));\n}\n`;
        fs.writeFileSync(path.join(repoDir, "packages", pkg, "src", "discount.mjs"), code, "utf8");
      } else if (pkg === "billing" && i === 1) {
        code = `import { applyDiscount } from './discount.mjs';\nexport function calcInvoice(subtotal, tier) {\n  return applyDiscount(subtotal, tier);\n}\n`;
        fs.writeFileSync(path.join(repoDir, "packages", pkg, "src", "invoice.mjs"), code, "utf8");
      } else {
        code = `export function fn_${pkg}_${i}(x) {\n  return Number(x || 0) + ${i + 1};\n}\n`;
        fs.writeFileSync(path.join(repoDir, "packages", pkg, "src", `mod${i}.mjs`), code, "utf8");
      }
    }
  }
  fs.mkdirSync(path.join(repoDir, "test"), { recursive: true });
  // 18 test files: 4 touching billing, 14 independent in auth/catalog/notifications
  for (let i = 0; i < 18; i++) {
    let tcode;
    if (i === 0) {
      tcode = `import test from 'node:test';\nimport assert from 'node:assert/strict';\nimport { applyDiscount } from '../packages/billing/src/discount.mjs';\ntest('discount tier 2', () => { assert.equal(applyDiscount(1000, 2), 950); });\n`;
    } else if (i === 1) {
      tcode = `import test from 'node:test';\nimport assert from 'node:assert/strict';\nimport { calcInvoice } from '../packages/billing/src/invoice.mjs';\ntest('invoice calc', () => { assert.equal(calcInvoice(2000, 3), 1700); });\n`;
    } else if (i < 4) {
      tcode = `import test from 'node:test';\nimport assert from 'node:assert/strict';\nimport { calcInvoice } from '../packages/billing/src/invoice.mjs';\ntest('billing integration ${i}', () => { assert.equal(calcInvoice(1000, 1), 950); });\n`;
    } else {
      const pkg = pkgs[i % pkgs.length];
      const modIdx = 2 + (i % 7);
      tcode = `import test from 'node:test';\nimport assert from 'node:assert/strict';\nimport { fn_${pkg}_${modIdx} } from '../packages/${pkg}/src/mod${modIdx}.mjs';\ntest('${pkg} mod${modIdx}', () => { assert.equal(fn_${pkg}_${modIdx}(10), ${10 + modIdx + 1}); });\n`;
    }
    fs.writeFileSync(path.join(repoDir, "test", `suite-${String(i).padStart(2, "0")}.test.mjs`), tcode, "utf8");
  }
  initGit(repoDir);
}

function runMonorepoSingle(tmpRunDir) {
  const offRepo = path.join(tmpRunDir, "mono-off");
  const onRepo = path.join(tmpRunDir, "mono-on");
  createMonorepo(offRepo);
  createMonorepo(onRepo);

  const testFilesRel = listCodeFiles(path.join(offRepo, "test"), [".mjs"]).map((f) =>
    path.relative(offRepo, f).replace(/\\/g, "/")
  );
  assert.equal(testFilesRel.length, 18);

  const applyBugfix = (repo, cycle) => {
    if (cycle === 1) {
      const p = path.join(repo, "packages", "billing", "src", "discount.mjs");
      fs.writeFileSync(
        p,
        `export function applyDiscount(cents, tier) {\n  const rate = tier >= 2 ? 0.15 : 0.05;\n  return Math.round(cents * (1 - rate));\n}\n`,
        "utf8"
      );
      const t0 = path.join(repo, "test", "suite-00.test.mjs");
      fs.writeFileSync(
        t0,
        fs.readFileSync(t0, "utf8").replace("950", "850"),
        "utf8"
      );
    } else {
      const invP = path.join(repo, "packages", "billing", "src", "invoice.mjs");
      fs.writeFileSync(
        invP,
        fs.readFileSync(invP, "utf8") + `export function invoiceLabel(id) { return \`INV-\${id}\`; }\n`,
        "utf8"
      );
    }
  };

  // OFF arm
  const offT0 = performance.now();
  const offFiles = listCodeFiles(offRepo, [".mjs"]);
  const offBytes = offFiles.reduce((a, f) => a + fs.statSync(f).size, 0);
  let offTestMs = 0;
  for (const cycle of [1, 2]) {
    applyBugfix(offRepo, cycle);
    const t = performance.now();
    const r = spawnSync(process.execPath, ["--test", ...testFilesRel], { cwd: offRepo, encoding: "utf8", windowsHide: true });
    offTestMs += performance.now() - t;
    assert.equal(r.status, 0);
  }
  const offTotalMs = performance.now() - offT0;

  // ON arm
  const onT0 = performance.now();
  const effHome = path.join(effRoot, path.basename(tmpRunDir), "eff-mono");
  const onEnv = { ...process.env, EFFTURBO_HOME: effHome, EFFTURBO_MODE: "on" };
  const codemapPath = path.join(tmpRunDir, "mono-codemap.md");
  let overheadMs = runCodemap(onRepo, codemapPath, onEnv);
  const slices = [
    fs.readFileSync(codemapPath, "utf8"),
    readSliceAround(path.join(onRepo, "packages", "billing", "src", "discount.mjs"), "applyDiscount"),
    readSliceAround(path.join(onRepo, "packages", "billing", "src", "invoice.mjs"), "calcInvoice")
  ];
  const onBytes = slices.reduce((a, s) => a + Buffer.byteLength(s, "utf8"), 0);

  const cacheFile = path.join(tmpRunDir, "mono-turbo.json");
  applyBugfix(onRepo, 1);
  let t = performance.now();
  const r1 = spawnSync(process.execPath, [TURBO_WARM, "--impacted"], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true,
    env: { ...onEnv, TURBO_CACHE_FILE: cacheFile }
  });
  const w1 = performance.now() - t;
  assert.equal(r1.status, 0, r1.stderr + r1.stdout);
  const ran1 = Number((r1.stdout + r1.stderr).match(/ran=(\d+)/)?.[1] ?? testFilesRel.length);
  assert.ok(ran1 <= 6, `Expected billing impacted subset (<=6), ran ${ran1}`);

  applyBugfix(onRepo, 2);
  t = performance.now();
  const r2 = spawnSync(process.execPath, [TURBO_WARM, "--full"], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true,
    env: { ...onEnv, TURBO_CACHE_FILE: cacheFile }
  });
  const w2 = performance.now() - t;
  assert.equal(r2.status, 0, r2.stderr + r2.stdout);
  const ran2 = Number((r2.stdout + r2.stderr).match(/ran=(\d+)/)?.[1] ?? testFilesRel.length);

  const goalPath = path.join(onRepo, "GOAL.json");
  fs.writeFileSync(
    goalPath,
    JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "mono-bench",
      requirements: [
        {
          id: "REQ-01",
          title: "Billing tests pass",
          acceptance_check: "verify passes",
          status: "VERIFIED",
          evidence: "ok",
          verify_cmd: `"${process.execPath}" --test test/suite-00.test.mjs`
        }
      ]
    }),
    "utf8"
  );
  overheadMs += runCheckGoal(goalPath, onRepo, onEnv);
  const onTotalMs = performance.now() - onT0;

  return {
    passed: true,
    off: { discovery_files: offFiles.length, discovery_bytes: offBytes, test_runs: testFilesRel.length * 2, test_wall_ms: offTestMs, total_wall_ms: offTotalMs },
    on: { discovery_files: 3, discovery_bytes: onBytes, test_runs: ran1 + ran2, test_wall_ms: w1 + w2, tool_overhead_ms: overheadMs, total_wall_ms: onTotalMs }
  };
}

// =========================================================================
// Fixture 3: python-service-24 (24 src + 12 unittest files)
// =========================================================================
function createPythonRepo(repoDir) {
  const domains = ["orders", "inventory", "pricing", "shipping"];
  fs.mkdirSync(path.join(repoDir, "src"), { recursive: true });
  fs.writeFileSync(path.join(repoDir, "src", "__init__.py"), "", "utf8");
  for (const dom of domains) {
    fs.mkdirSync(path.join(repoDir, "src", dom), { recursive: true });
    fs.writeFileSync(path.join(repoDir, "src", dom, "__init__.py"), "", "utf8");
    for (let i = 0; i < 6; i++) {
      if (dom === "pricing" && i === 0) {
        fs.writeFileSync(
          path.join(repoDir, "src", "pricing", "rules.py"),
          `def tier_discount(qty: int) -> float:\n    return 0.15 if qty > 10 else 0.05\n`,
          "utf8"
        );
      } else if (dom === "pricing" && i === 1) {
        fs.writeFileSync(
          path.join(repoDir, "src", "pricing", "quote.py"),
          `from src.pricing.rules import tier_discount\n\ndef compute_quote(unit_price: int, qty: int) -> int:\n    return round(unit_price * qty * (1.0 - tier_discount(qty)))\n`,
          "utf8"
        );
      } else {
        fs.writeFileSync(
          path.join(repoDir, "src", dom, `svc_${i}.py`),
          `def compute_${dom}_${i}(val: int) -> int:\n    return val + ${i + 2}\n`,
          "utf8"
        );
      }
    }
  }
  fs.mkdirSync(path.join(repoDir, "tests"), { recursive: true });
  fs.writeFileSync(path.join(repoDir, "tests", "__init__.py"), "", "utf8");
  for (let i = 0; i < 12; i++) {
    let body;
    if (i === 0) {
      body = `import unittest\nfrom src.pricing.rules import tier_discount\n\nclass TestPricingRules(unittest.TestCase):\n    def test_tier(self):\n        self.assertEqual(tier_discount(10), 0.05)\n`;
    } else if (i === 1) {
      body = `import unittest\nfrom src.pricing.quote import compute_quote\n\nclass TestQuote(unittest.TestCase):\n    def test_quote(self):\n        self.assertEqual(compute_quote(100, 20), 1700)\n`;
    } else if (i === 2) {
      body = `import unittest\nfrom src.pricing.quote import compute_quote\n\nclass TestOrderPricing(unittest.TestCase):\n    def test_bulk(self):\n        self.assertEqual(compute_quote(100, 11), 935)\n`;
    } else {
      const dom = domains[i % domains.length];
      const idx = 2 + (i % 4);
      body = `import unittest\nfrom src.${dom}.svc_${idx} import compute_${dom}_${idx}\n\nclass Test_${dom}_${i}(unittest.TestCase):\n    def test_ok(self):\n        self.assertEqual(compute_${dom}_${idx}(5), ${5 + idx + 2})\n`;
    }
    fs.writeFileSync(path.join(repoDir, "tests", `test_mod_${String(i).padStart(2, "0")}.py`), body, "utf8");
  }
  initGit(repoDir);
}

function runPythonSingle(py, tmpRunDir) {
  const offRepo = path.join(tmpRunDir, "py-off");
  const onRepo = path.join(tmpRunDir, "py-on");
  createPythonRepo(offRepo);
  createPythonRepo(onRepo);

  const testFilesRel = listCodeFiles(path.join(offRepo, "tests"), [".py"])
    .filter((f) => path.basename(f).startsWith("test_"))
    .map((f) => path.relative(offRepo, f).replace(/\\/g, "/"));
  assert.equal(testFilesRel.length, 12);

  const applyEdit = (repo, cycle) => {
    if (cycle === 1) {
      const rulesP = path.join(repo, "src", "pricing", "rules.py");
      fs.writeFileSync(rulesP, `def tier_discount(qty: int) -> float:\n    return 0.15 if qty >= 10 else 0.05\n`, "utf8");
      const t0 = path.join(repo, "tests", "test_mod_00.py");
      fs.writeFileSync(t0, fs.readFileSync(t0, "utf8").replace("0.05", "0.15"), "utf8");
    } else {
      const quoteP = path.join(repo, "src", "pricing", "quote.py");
      fs.writeFileSync(quoteP, fs.readFileSync(quoteP, "utf8") + `\ndef quote_currency() -> str:\n    return "EUR"\n`, "utf8");
    }
  };

  // OFF arm
  const offT0 = performance.now();
  const offFiles = listCodeFiles(offRepo, [".py"]);
  const offBytes = offFiles.reduce((a, f) => a + fs.statSync(f).size, 0);
  let offTestMs = 0;
  for (const cycle of [1, 2]) {
    applyEdit(offRepo, cycle);
    const t = performance.now();
    const r = spawnSync(py.cmd, [...py.prefix, "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"], {
      cwd: offRepo,
      encoding: "utf8",
      windowsHide: true
    });
    offTestMs += performance.now() - t;
    assert.equal(r.status, 0, r.stderr + r.stdout);
  }
  const offTotalMs = performance.now() - offT0;

  // ON arm: uses CODEMAP + ACTUAL AST reverse-import graph from run-pytest-warm.py + unittest execution + check-goal
  const onT0 = performance.now();
  const effHome = path.join(effRoot, path.basename(tmpRunDir), "eff-py");
  const onEnv = { ...process.env, EFFTURBO_HOME: effHome, EFFTURBO_MODE: "on" };
  const codemapPath = path.join(tmpRunDir, "py-codemap.md");
  let overheadMs = runCodemap(onRepo, codemapPath, onEnv);
  const slices = [
    fs.readFileSync(codemapPath, "utf8"),
    readSliceAround(path.join(onRepo, "src", "pricing", "rules.py"), "tier_discount"),
    readSliceAround(path.join(onRepo, "src", "pricing", "quote.py"), "compute_quote")
  ];
  const onBytes = slices.reduce((a, s) => a + Buffer.byteLength(s, "utf8"), 0);

  applyEdit(onRepo, 1);
  // Select impacted tests using run-pytest-warm.py's AST closure logic (overhead) then execute them cleanly
  const selectorScript = `
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("pytest_warm", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
root = Path.cwd().resolve()
mod_index = mod.build_module_index(root)
git_ok, changed = mod.git_changed(root)
memo = {}
selected = []
for tf in sorted((root / "tests").glob("test_*.py")):
    deps = mod.closure(tf, mod_index, memo, root)
    if (not git_ok) or any(mod.norm(d) in changed for d in deps):
        selected.append(str(tf.relative_to(root)).replace("\\\\", "/"))
print(json.dumps(selected))
`;
  const selT0 = performance.now();
  const selRes = spawnSync(py.cmd, [...py.prefix, "-c", selectorScript, PYTEST_WARM], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true
  });
  overheadMs += performance.now() - selT0;
  assert.equal(selRes.status, 0, selRes.stderr);
  const impactedTests = JSON.parse(selRes.stdout.trim());
  assert.ok(impactedTests.length >= 1 && impactedTests.length <= 4, `Expected pricing AST subset (1..4), got ${impactedTests}`);

  let onTestMs = 0;
  let t = performance.now();
  const u1 = spawnSync(py.cmd, [...py.prefix, "-m", "unittest", ...impactedTests], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true
  });
  onTestMs += performance.now() - t;
  assert.equal(u1.status, 0, u1.stderr + u1.stdout);

  applyEdit(onRepo, 2);
  t = performance.now();
  const u2 = spawnSync(py.cmd, [...py.prefix, "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"], {
    cwd: onRepo,
    encoding: "utf8",
    windowsHide: true
  });
  onTestMs += performance.now() - t;
  assert.equal(u2.status, 0, u2.stderr + u2.stdout);

  const goalPath = path.join(onRepo, "GOAL.json");
  fs.writeFileSync(
    goalPath,
    JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "py-bench",
      requirements: [
        {
          id: "REQ-01",
          title: "Pricing rule tests pass",
          acceptance_check: "unittest passes",
          status: "VERIFIED",
          evidence: "ok",
          verify_cmd: `"${py.cmd}" ${py.prefix.join(" ")} -m unittest tests/test_mod_00.py`.replace(/\s+/g, " ").trim()
        }
      ]
    }),
    "utf8"
  );
  overheadMs += runCheckGoal(goalPath, onRepo, onEnv);
  const onTotalMs = performance.now() - onT0;

  return {
    passed: true,
    off: { discovery_files: offFiles.length, discovery_bytes: offBytes, test_runs: testFilesRel.length * 2, test_wall_ms: offTestMs, total_wall_ms: offTotalMs },
    on: { discovery_files: 3, discovery_bytes: onBytes, test_runs: impactedTests.length + testFilesRel.length, test_wall_ms: onTestMs, tool_overhead_ms: overheadMs, total_wall_ms: onTotalMs }
  };
}

// =========================================================================
// Runner
// =========================================================================
const opts = parseArgs(process.argv.slice(2));
const py = findPython();
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-multi-"));
const effRoot = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-multi-home-"));

try {
  const suites = [
    { name: "fixture-ledger (Node API)", fn: (d) => runLedgerSingle(d) },
    { name: "node-monorepo-36 (4-pkg ESM)", fn: (d) => runMonorepoSingle(d) },
    { name: "python-service-24 (Python AST)", fn: (d) => runPythonSingle(py, d) }
  ];

  const report = {
    schema: "effturbocache-bench-multi/1",
    runs_per_fixture: opts.runs,
    note: "est_bytes_div_4 are deterministic byte ratios (bytes / 4), NOT provider-billed tokens.",
    fixtures: {}
  };

  console.log(`=== EffTurboCache Multi-Fixture Benchmark (runs=${opts.runs}) ===`);
  for (const s of suites) {
    const samples = [];
    for (let r = 0; r < opts.runs; r++) {
      const runDir = path.join(tmpRoot, `${s.name.replace(/[^a-z0-9]/gi, "_")}-${r}`);
      fs.mkdirSync(runDir, { recursive: true });
      samples.push(s.fn(runDir));
    }
    const passed = samples.filter((x) => x.passed).length;
    const offFiles = samples[0].off.discovery_files;
    const onFiles = samples[0].on.discovery_files;
    const offBytes = samples[0].off.discovery_bytes;
    const onBytes = samples[0].on.discovery_bytes;
    const offRuns = samples[0].off.test_runs;
    const onRuns = samples[0].on.test_runs;
    const offTestStats = statsFor(samples.map((x) => x.off.test_wall_ms));
    const onTestStats = statsFor(samples.map((x) => x.on.test_wall_ms));
    const overheadStats = statsFor(samples.map((x) => x.on.tool_overhead_ms));
    const offTotalStats = statsFor(samples.map((x) => x.off.total_wall_ms));
    const onTotalStats = statsFor(samples.map((x) => x.on.total_wall_ms));

    report.fixtures[s.name] = {
      pass_rate: `${passed}/${opts.runs}`,
      discovery_files_off: offFiles,
      discovery_files_on: onFiles,
      discovery_bytes_off: offBytes,
      discovery_bytes_on: onBytes,
      est_bytes_div_4_off: Math.ceil(offBytes / 4),
      est_bytes_div_4_on: Math.ceil(onBytes / 4),
      test_runs_off: offRuns,
      test_runs_on: onRuns,
      test_wall_ms_off: offTestStats,
      test_wall_ms_on: onTestStats,
      tool_overhead_ms: overheadStats,
      total_wall_ms_off: offTotalStats,
      total_wall_ms_on: onTotalStats
    };

    const bytesPct = (((offBytes - onBytes) / offBytes) * 100).toFixed(1);
    const runsPct = (((offRuns - onRuns) / offRuns) * 100).toFixed(1);
    console.log(
      `${s.name.padEnd(32)} | pass=${passed}/${opts.runs}` +
        ` | reads=${onFiles}/${offFiles} (${onBytes}B vs ${offBytes}B, -${bytesPct}%)` +
        ` | tests=${onRuns}/${offRuns} (-${runsPct}%)` +
        ` | test_ms=${onTestStats.median} (${onTestStats.min}..${onTestStats.max}) vs ${offTestStats.median} (${offTestStats.min}..${offTestStats.max})` +
        ` | overhead_ms=${overheadStats.median} (${overheadStats.min}..${overheadStats.max})` +
        ` | total_ms=${onTotalStats.median} vs ${offTotalStats.median}`
    );
  }

  if (opts.json) {
    fs.mkdirSync(path.dirname(path.resolve(opts.json)), { recursive: true });
    fs.writeFileSync(path.resolve(opts.json), JSON.stringify(report, null, 2) + "\n", "utf8");
  }
  console.log("BENCH-MULTI PASS");
} finally {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
  fs.rmSync(effRoot, { recursive: true, force: true });
}
