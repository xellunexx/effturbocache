#!/usr/bin/env node
/**
 * Live Single-Task A/B Runner (Claude Code / compatible CLI).
 * Default mode is --dry-run (0 LLM spend: builds both sandboxes, verifies baseline fails, validates independent grader).
 * Pass --live to execute real LLM runs on both arms (EFFTURBO_DISABLED=1 vs full EffTurboCache) and grade both outputs.
 */

import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const FIXTURE_DIR = path.join(ROOT, "bench", "fixture-ledger");
const TASK_MD = path.join(ROOT, "bench", "TASK.md");
const CLI = path.join(ROOT, "bin", "effturbocache.mjs");
const TURBO_WARM = path.join(ROOT, "skills", "fast-tests", "templates", "run-turbo-warm.mjs");

function parseArgs(argv) {
  const opts = { live: false, cli: "claude", model: "", out: "" };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--live") opts.live = true;
    else if (a === "--dry-run") opts.live = false;
    else if (a === "--cli" && argv[i + 1]) opts.cli = argv[++i];
    else if (a === "--model" && argv[i + 1]) opts.model = argv[++i];
    else if (a === "--out" && argv[i + 1]) opts.out = argv[++i];
  }
  return opts;
}

function initGitRepo(dest) {
  fs.cpSync(FIXTURE_DIR, dest, { recursive: true });
  for (const args of [
    ["init", "-q"],
    ["config", "user.name", "bench-ab-live"],
    ["config", "user.email", "bench-ab-live@example.invalid"],
    ["config", "commit.gpgsign", "false"],
    ["add", "-A"],
    ["commit", "-q", "-m", "baseline"]
  ]) {
    execFileSync("git", args, { cwd: dest, stdio: "pipe", windowsHide: true });
  }
}

async function gradeWorkspace(repo) {
  const unitTests = fs.readdirSync(path.join(repo, "test", "unit")).map((f) => `test/unit/${f}`);
  const intTests = fs.readdirSync(path.join(repo, "test", "integration")).map((f) => `test/integration/${f}`);
  const testRun = spawnSync(process.execPath, ["--test", ...unitTests, ...intTests], {
    cwd: repo,
    encoding: "utf8",
    windowsHide: true
  });
  // Probe in a fresh child Node process so earlier imports (e.g. baseline grading) never pollute ESM cache
  const probeScript = [
    `import { createLedgerServer, ROUTES } from './src/server.mjs';`,
    `if (!ROUTES || Object.keys(ROUTES).length < 7) { console.log(JSON.stringify({ ok: false, detail: 'ROUTES manifest missing 7th route' })); process.exit(0); }`,
    `const { server } = createLedgerServer();`,
    `await new Promise((r) => server.listen(0, '127.0.0.1', r));`,
    `try {`,
    `  const res = await fetch(\`http://127.0.0.1:\${server.address().port}/api/v1/reports/tax-summary?region=DE\`);`,
    `  const body = await res.json();`,
    `  const ok = res.status === 200 && body.count === 1 && body.grand_total_cents === body.subtotal_cents + body.tax_cents;`,
    `  console.log(JSON.stringify({ ok, detail: \`HTTP \${res.status} count=\${body.count}\` }));`,
    `} finally {`,
    `  await new Promise((r) => server.close(r));`,
    `}`
  ].join("\n");
  const probe = spawnSync(process.execPath, ["--input-type=module", "-e", probeScript], {
    cwd: repo,
    encoding: "utf8",
    windowsHide: true
  });
  let httpOk = false;
  let httpDetail = (probe.stderr || probe.stdout || "").trim().slice(0, 200);
  try {
    const line = (probe.stdout || "").trim().split(/\r?\n/).pop();
    const parsed = JSON.parse(line || "{}");
    httpOk = Boolean(parsed.ok);
    httpDetail = String(parsed.detail || httpDetail);
  } catch {}
  return {
    tests_passed: testRun.status === 0,
    http_ok: httpOk,
    http_detail: httpDetail
  };
}

function buildArmPrompts(armOffDir, armOnDir) {
  const rawTask = fs.readFileSync(TASK_MD, "utf8");

  // Prepare Arm B control-plane assets inside armOnDir (not tracked unless agent writes code)
  const codemapOut = path.join(armOnDir, "CODEMAP.md");
  spawnSync(process.execPath, [CLI, "codemap", "--root", armOnDir, "--out", codemapOut], {
    cwd: armOnDir,
    encoding: "utf8",
    env: { ...process.env, EFFTURBO_MODE: "on" }
  });
  fs.mkdirSync(path.join(armOnDir, "tools"), { recursive: true });
  fs.copyFileSync(TURBO_WARM, path.join(armOnDir, "tools", "run-turbo-warm.mjs"));

  const promptOff = [
    `Work in ${armOffDir}.`,
    rawTask
  ].join("\n\n");

  const promptOn = [
    `Work in ${armOnDir}.`,
    `EFFTURBO_MODE=ON CONTROL PLANE BRIEF:`,
    `- Read CODEMAP.md first for @line start hints instead of scanning every file blindly.`,
    `- Pre-flight warning: test/integration/contract-trap.test.mjs asserts Object.keys(ROUTES).length === 6; update it intentionally when adding the 7th route.`,
    `- Test discipline (Tier 0 -> Tier 1 -> Tier 2):`,
    `  1) After fixing tax.mjs, run Tier 0 only: node --test test/unit/tax.test.mjs`,
    `  2) After adding the route & tests, run Tier 1: node tools/run-turbo-warm.mjs --impacted`,
    `  3) At final closeout only, run Tier 2: TURBO_NO_CACHE=1 node tools/run-turbo-warm.mjs --full`,
    `- Keep HTTP servers ephemeral (port 0) and close all spawned handles before finishing.`,
    rawTask
  ].join("\n\n");

  return { promptOff, promptOn };
}

function runLiveClaude(cliBin, cwd, prompt, envOverrides, model) {
  const args = [
    "-p",
    prompt,
    "--output-format",
    "json",
    "--permission-mode",
    "auto",
    "--allowedTools",
    "Read,Edit,Write,Glob,Grep,Bash",
    "--max-budget-usd",
    "2"
  ];
  if (model) args.push("--model", model);
  const res = spawnSync(cliBin, args, { cwd, encoding: "utf8", env: { ...process.env, ...envOverrides }, windowsHide: true });
  let parsed = null;
  try { parsed = JSON.parse(res.stdout || "{}"); } catch {}
  const usage = parsed?.usage || {};
  let diffStat = "";
  try {
    diffStat = execFileSync("git", ["diff", "--stat"], { cwd, encoding: "utf8", windowsHide: true }).trim();
  } catch {}
  return {
    exit: res.status ?? 1,
    is_error: Boolean(parsed?.is_error),
    duration_ms: parsed?.duration_ms ?? null,
    num_turns: parsed?.num_turns ?? null,
    total_cost_usd: parsed?.total_cost_usd ?? null,
    input_tokens: usage.input_tokens ?? null,
    cache_read_input_tokens: usage.cache_read_input_tokens ?? null,
    cache_creation_input_tokens: usage.cache_creation_input_tokens ?? null,
    output_tokens: usage.output_tokens ?? null,
    model_usage: parsed?.modelUsage || null,
    diff_stat: diffStat,
    stderr: (res.stderr || "").slice(0, 400)
  };
}

const opts = parseArgs(process.argv.slice(2));
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-liveab-"));

try {
  const armOffDir = path.join(tmpRoot, "arm-off");
  const armOnDir = path.join(tmpRoot, "arm-on");
  initGitRepo(armOffDir);
  initGitRepo(armOnDir);

  const { promptOff, promptOn } = buildArmPrompts(armOffDir, armOnDir);
  const baseGrade = await gradeWorkspace(armOffDir);
  if (baseGrade.tests_passed || baseGrade.http_ok) {
    throw new Error("Baseline fixture unexpectedly passed before agent execution");
  }

  if (!opts.live) {
    console.log("=== EffTurboCache Live A/B Runner (Dry-Run) ===");
    console.log(`fixture:        ${FIXTURE_DIR}`);
    console.log(`baseline grade: tests_passed=${baseGrade.tests_passed} http_ok=${baseGrade.http_ok} (${baseGrade.http_detail})`);
    console.log(`arm-off prompt: ${Buffer.byteLength(promptOff)} B | EFFTURBO_DISABLED=1`);
    console.log(`arm-on  prompt: ${Buffer.byteLength(promptOn)} B | EFFTURBO_MODE=on + CODEMAP.md + run-turbo-warm.mjs`);
    console.log(`live command:   ${opts.cli} -p "<prompt>" --output-format json --permission-mode auto --allowedTools Read,Edit,Write,Glob,Grep,Bash --max-budget-usd 2${opts.model ? ` --model ${opts.model}` : ""}`);
    console.log("LIVE-AB DRYRUN READY");
    process.exit(0);
  }

  const baseProc = path.join(tmpRoot, "proc-base.json");
  spawnSync(process.execPath, [CLI, "proc-audit", "--baseline", baseProc, "--scope", "effturbo-liveab"], { encoding: "utf8" });

  const offRes = runLiveClaude(opts.cli, armOffDir, promptOff, { EFFTURBO_DISABLED: "1", EFFTURBO_MODE: "off" }, opts.model);
  const offGrade = await gradeWorkspace(armOffDir);

  const onRes = runLiveClaude(opts.cli, armOnDir, promptOn, { EFFTURBO_MODE: "on" }, opts.model);
  const onGrade = await gradeWorkspace(armOnDir);

  const procDiff = spawnSync(process.execPath, [CLI, "proc-audit", "--diff", baseProc, "--scope", "effturbo-liveab"], { encoding: "utf8" });
  const report = {
    schema: "effturbocache-live-ab/1",
    cli: opts.cli,
    model: opts.model || "default",
    arm_off: { run: offRes, grade: offGrade },
    arm_on: { run: onRes, grade: onGrade },
    proc_audit_clean: procDiff.status === 0
  };

  if (opts.out) {
    const outPath = path.resolve(opts.out);
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, JSON.stringify(report, null, 2) + "\n", "utf8");
  }
  console.log(JSON.stringify(report, null, 2));
  process.exit(offGrade.tests_passed && onGrade.tests_passed && onGrade.http_ok ? 0 : 1);
} finally {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
