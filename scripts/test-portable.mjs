#!/usr/bin/env node
/**
 * Zero-dependency portable verification suite for EffTurboCache.
 * Runs cross-platform on Windows, macOS, and Linux (Node >= 18 + Python 3 sqlite3 FTS5).
 */

import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { resolveSafeStaticPath, startStaticServer } from "./ui-smoke.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const CLI = path.join(ROOT, "bin", "effturbocache.mjs");

function runCli(args, extraEnv = {}) {
  return spawnSync(process.execPath, [CLI, ...args], {
    cwd: ROOT,
    encoding: "utf8",
    env: { ...process.env, ...extraEnv }
  });
}

function runMcpSession(requests, extraEnv = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [CLI, "mcp-mem"], {
      cwd: ROOT,
      env: { ...process.env, ...extraEnv },
      stdio: ["pipe", "pipe", "pipe"]
    });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (d) => { stdout += d; });
    child.stderr.on("data", (d) => { stderr += d; });
    child.on("error", reject);
    child.on("close", (code) => {
      if (code !== 0) {
        return reject(new Error(`mcp-mem exited ${code}: ${stderr}`));
      }
      const lines = stdout.split(/\r?\n/).filter((l) => l.trim().length > 0);
      try {
        resolve(lines.map((l) => JSON.parse(l)));
      } catch (e) {
        reject(new Error(`Invalid JSON-RPC output: ${e.message}\nRAW:\n${stdout}`));
      }
    });
    for (const req of requests) {
      child.stdin.write(JSON.stringify(req) + "\n");
    }
    child.stdin.end();
  });
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-test-"));
let passed = 0;

function pass(name, detail = "") {
  passed++;
  console.log(`[PASS] ${name}${detail ? ` (${detail})` : ""}`);
}

try {
  // 1. doctor
  {
    const r = runCli(["doctor"]);
    assert.equal(r.status, 0, `doctor exited ${r.status}: ${r.stderr}\n${r.stdout}`);
    for (const check of ["node", "python_fts5", "codemap", "skills", "manifests"]) {
      assert.match(r.stdout, new RegExp(`${check}\\s+PASS`), `doctor missing PASS for ${check}`);
    }
    pass("doctor");
  }

  // 2. codemap (including arrow functions, classes, methods, dynamic import)
  {
    const sampleRepo = path.join(tmpDir, "sample-app");
    fs.mkdirSync(path.join(sampleRepo, "src"), { recursive: true });
    fs.writeFileSync(
      path.join(sampleRepo, "src", "api.ts"),
      [
        "export interface InvoiceRow { id: string; }",
        "export const fetchTax = async (rate: number) => rate * 1.2;",
        "class LedgerStore {",
        "  computeBalance(total: number): number {",
        "    return total;",
        "  }",
        "}",
        "app.get('/health', (_req, res) => res.end('ok'));",
        "const lazyMod = () => import('./helper.js');"
      ].join("\n"),
      "utf8"
    );
    const outMap = path.join(tmpDir, "CODEMAP.md");
    const r = runCli(["codemap", "--root", sampleRepo, "--out", outMap]);
    assert.equal(r.status, 0, `codemap exited ${r.status}: ${r.stderr}`);
    const cm = fs.readFileSync(outMap, "utf8");
    assert.match(cm, /type:InvoiceRow@1/);
    assert.match(cm, /fetchTax@2/);
    assert.match(cm, /class:LedgerStore@3/);
    assert.match(cm, /\.computeBalance@4/);
    assert.match(cm, /GET \/health@8/);
    assert.match(cm, /deps:\s*\.\/helper\.js/);

    // Force truncation on this repository and verify explicit WARNING banner
    const truncMap = path.join(tmpDir, "CODEMAP.trunc.md");
    const rTrunc = spawnSync(
      process.execPath,
      [path.join(ROOT, "scripts", "gen-codemap.mjs"), "--root", ROOT, "--out", truncMap, "--max-bytes", "4000"],
      { cwd: ROOT, encoding: "utf8" }
    );
    assert.equal(rTrunc.status, 0, rTrunc.stderr);
    const truncTxt = fs.readFileSync(truncMap, "utf8");
    assert.match(truncTxt, /WARNING: TRUNCATED at 4000B/);
    pass("codemap");
  }

  // 3. init-goal + check-goal (LOCKED -> empty evidence rejected -> GOAL_MET + --verify)
  {
    const goalPath = path.join(tmpDir, "demo.goal.json");
    const init = runCli(["init-goal", "--pipeline", "demo-pipe", "--outcome", "Ship safely", "--out", goalPath]);
    assert.equal(init.status, 0, init.stderr);
    const locked = runCli(["check-goal", goalPath]);
    assert.equal(locked.status, 2, `expected exit 2 for locked goal, got ${locked.status}`);
    assert.match(locked.stdout, /SHIP_LOCKED/);

    const doc = JSON.parse(fs.readFileSync(goalPath, "utf8"));
    for (const req of doc.requirements) {
      req.status = "VERIFIED";
      req.evidence = "";
    }
    fs.writeFileSync(goalPath, JSON.stringify(doc, null, 2) + "\n", "utf8");
    const noEv = runCli(["check-goal", goalPath]);
    assert.equal(noEv.status, 2, `expected exit 2 when VERIFIED lacks evidence: ${noEv.stdout}`);
    assert.match(noEv.stdout, /UNVERIFIED_NO_EVIDENCE/);

    for (const req of doc.requirements) {
      req.evidence = "unit verified";
    }
    doc.requirements[0].verify_cmd = `"${process.execPath}" -e "process.exit(0)"`;
    fs.writeFileSync(goalPath, JSON.stringify(doc, null, 2) + "\n", "utf8");

    const met = runCli(["check-goal", goalPath, "--verify"]);
    assert.equal(met.status, 0, `expected exit 0 for verified goal: ${met.stdout}`);
    assert.match(met.stdout, /VERIFY PASS/);
    assert.match(met.stdout, /GOAL_MET/);

    doc.requirements[0].verify_cmd = `"${process.execPath}" -e "process.exit(1)"`;
    fs.writeFileSync(goalPath, JSON.stringify(doc, null, 2) + "\n", "utf8");
    const failVer = runCli(["check-goal", goalPath, "--verify"]);
    assert.equal(failVer.status, 2, `expected exit 2 when verify_cmd fails: ${failVer.stdout}`);
    assert.match(failVer.stdout, /VERIFY_CMD_FAIL/);
    pass("init-goal + check-goal (--verify & evidence)");
  }

  // 4. proc-audit baseline/diff strict exit verdict + zero orphan cleanup
  {
    const marker = `effturbo_orphan_probe_${Date.now()}`;
    const inv = runCli(["proc-audit"]);
    assert.equal(inv.status, 0, inv.stderr);
    assert.match(inv.stdout, /MODE=inventory/);

    const baseFile = path.join(tmpDir, "proc-baseline.json");
    const b = runCli(["proc-audit", "--baseline", baseFile, "--scope", marker]);
    assert.equal(b.status, 0, b.stderr);
    assert.match(b.stdout, /PROC-AUDIT BASELINE SAVED/);

    const clean = runCli(["proc-audit", "--diff", baseFile, "--scope", marker]);
    assert.equal(clean.status, 0, `expected exit 0 when clean: ${clean.stdout}`);
    assert.match(clean.stdout, /PROC-AUDIT CLEAN \| new=0/);

    const sleeper = spawn(process.execPath, ["-e", `process.stdout.write("READY\\n"); setTimeout(() => {}, 20000); // ${marker}`], {
      stdio: ["ignore", "pipe", "ignore"]
    });
    await new Promise((resolve, reject) => {
      const to = setTimeout(() => reject(new Error("sleeper did not emit READY within 5s")), 5000);
      let buf = "";
      sleeper.stdout.setEncoding("utf8");
      sleeper.stdout.on("data", (chunk) => {
        buf += chunk;
        if (buf.includes("READY")) {
          clearTimeout(to);
          resolve();
        }
      });
      sleeper.on("error", (err) => {
        clearTimeout(to);
        reject(err);
      });
    });
    try {
      const baseWithSleeper = path.join(tmpDir, "proc-baseline-live.json");
      const b2 = runCli(["proc-audit", "--baseline", baseWithSleeper, "--scope", marker]);
      assert.equal(b2.status, 0, b2.stderr);
      const b2Doc = JSON.parse(fs.readFileSync(baseWithSleeper, "utf8"));
      assert.equal(b2Doc.schema, "effturbocache-proc-baseline/2");
      const sleeperIdent = b2Doc.identities.find((id) => String(id).startsWith(`${sleeper.pid}:`));
      assert.ok(sleeperIdent && sleeperIdent.length > `${sleeper.pid}:`.length, `baseline must record non-empty pid:start, got ${JSON.stringify(b2Doc.identities)}`);

      // Simulate PID reuse: same PID, different start timestamp -> diff MUST flag it as new
      b2Doc.identities = b2Doc.identities.map((id) =>
        String(id).startsWith(`${sleeper.pid}:`) ? `${sleeper.pid}:stale-reused-start` : id
      );
      fs.writeFileSync(baseWithSleeper, JSON.stringify(b2Doc, null, 2) + "\n", "utf8");
      const reused = runCli(["proc-audit", "--diff", baseWithSleeper, "--scope", marker]);
      assert.equal(reused.status, 1, `expected exit 1 when start timestamp changed (PID reuse): ${reused.stdout}`);

      const dirty = runCli(["proc-audit", "--diff", baseFile, "--scope", marker]);
      assert.equal(dirty.status, 1, `expected exit 1 on spawned orphan, got ${dirty.status}: ${dirty.stdout}`);
      assert.match(dirty.stdout, /PROC-AUDIT UNSAFE \| new=1/);
    } finally {
      try { sleeper.kill("SIGKILL"); } catch {}
    }

    // Wait briefly so OS tears down sleeper before final clean diff
    await new Promise((r) => setTimeout(r, 200));
    const afterClean = runCli(["proc-audit", "--diff", baseFile, "--scope", marker]);
    assert.equal(afterClean.status, 0, `expected clean after kill: ${afterClean.stdout}`);
    pass("proc-audit pid:start baseline/diff & PID-reuse guard");
  }

  // 5. mcp-mem local-only privacy boundary (ignores cloud API keys unless explicitly opted in)
  {
    const memHome = path.join(tmpDir, "mem-home-det");
    const resps = await runMcpSession(
      [
        { jsonrpc: "2.0", id: 1, method: "initialize", params: {} },
        { jsonrpc: "2.0", id: 2, method: "tools/list", params: {} },
        {
          jsonrpc: "2.0",
          id: 3,
          method: "tools/call",
          params: {
            name: "rig_remember",
            arguments: {
              project: "demo",
              kind: "ruling",
              title: "Keep keys private",
              body: "Never transmit local notes to external clouds without opt-in."
            }
          }
        },
        {
          jsonrpc: "2.0",
          id: 4,
          method: "tools/call",
          params: { name: "rig_recall", arguments: { query: "external clouds", project: "demo" } }
        },
        {
          jsonrpc: "2.0",
          id: 5,
          method: "tools/call",
          params: { name: "rig_consolidate", arguments: { project: "demo" } }
        },
        { jsonrpc: "2.0", id: 6, method: "tools/call", params: { name: "rig_stats", arguments: {} } }
      ],
      {
        EFFTURBO_HOME: memHome,
        GEMINI_API_KEY: "dummy-must-not-be-used",
        ANTHROPIC_API_KEY: "dummy-must-not-be-used",
        EFFTURBO_DISABLE_OLLAMA: "1"
      }
    );
    const byId = new Map(resps.map((r) => [r.id, r.result]));
    const toolNames = byId.get(2).tools.map((t) => t.name);
    assert.equal(toolNames.length, 10);
    for (const reqTool of ["rig_remember", "rig_recall", "rig_backup", "rig_export", "rig_restore"]) {
      assert.ok(toolNames.includes(reqTool), `missing tool ${reqTool}`);
    }
    const recall = JSON.parse(byId.get(4).content[0].text);
    assert.equal(recall.memories.length, 1);
    const cons = JSON.parse(byId.get(5).content[0].text);
    assert.equal(cons.backend, "deterministic_zero_llm");
    const stats = JSON.parse(byId.get(6).content[0].text);
    assert.equal(stats.allow_external_llm, false);
    pass("mcp-mem local-only deterministic privacy boundary");
  }

  // 6. mcp-mem real local Ollama fallback using mock HTTP server on loopback
  {
    const memHome2 = path.join(tmpDir, "mem-home-ollama");
    const srv = http.createServer((req, res) => {
      let body = "";
      req.on("data", (c) => { body += c; });
      req.on("end", () => {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ response: "LOCAL_OLLAMA_DIGEST: rule verified" }));
      });
    });
    await new Promise((resolve) => srv.listen(0, "127.0.0.1", resolve));
    const port = srv.address().port;
    try {
      const resps = await runMcpSession(
        [
          {
            jsonrpc: "2.0",
            id: 1,
            method: "tools/call",
            params: {
              name: "rig_remember",
              arguments: { project: "demo", kind: "gotcha", title: "CRLF", body: "Pin eol=lf in .gitattributes" }
            }
          },
          {
            jsonrpc: "2.0",
            id: 2,
            method: "tools/call",
            params: { name: "rig_consolidate", arguments: { project: "demo" } }
          }
        ],
        {
          EFFTURBO_HOME: memHome2,
          EFFTURBO_OLLAMA_URL: `http://127.0.0.1:${port}/api/generate`,
          EFFTURBO_OLLAMA_MODEL: "mock-local-qwen"
        }
      );
      const byId = new Map(resps.map((r) => [r.id, r.result]));
      const cons = JSON.parse(byId.get(2).content[0].text);
      assert.equal(cons.backend, "local_ollama:mock-local-qwen");
      assert.match(cons.summary.body, /LOCAL_OLLAMA_DIGEST/);
      pass("mcp-mem local Ollama fallback");
    } finally {
      await new Promise((resolve) => srv.close(resolve));
    }
  }

  // 7. Packaging sanity (npm pack --dry-run)
  {
    const r = process.platform === "win32"
      ? spawnSync("cmd.exe", ["/d", "/s", "/c", "npm pack --dry-run"], { cwd: ROOT, encoding: "utf8" })
      : spawnSync("npm", ["pack", "--dry-run"], { cwd: ROOT, encoding: "utf8" });
    assert.equal(r.status, 0, `npm pack --dry-run failed: ${r.stderr}`);
    const out = `${r.stdout}\n${r.stderr}`;
    for (const f of ["LICENSE", "README.md", "bin/effturbocache.mjs", "skills/brief-v5/SKILL.md", "mcp/rig-mem/server.py", ".claude-plugin/plugin.json"]) {
      assert.ok(out.includes(f), `npm pack tarball missing ${f}`);
    }
    pass("npm pack --dry-run");
  }

  // 8. Global toggle (on / off / status / env / --force)
  {
    const toggleHome = path.join(tmpDir, "toggle-home");
    const envOn = { EFFTURBO_HOME: toggleHome };
    const offRes = runCli(["toggle", "off", "--reason", "ab-test"], envOn);
    assert.equal(offRes.status, 0, offRes.stderr);
    assert.match(offRes.stdout, /EFFTURBO_MODE=OFF/);

    const stRes = runCli(["toggle", "status"], envOn);
    assert.equal(stRes.status, 0, stRes.stderr);
    assert.match(stRes.stdout, /EFFTURBO_MODE=OFF/);

    const bypassCodemap = runCli(["codemap", "--root", ROOT, "--out", path.join(tmpDir, "unused-cm.md")], envOn);
    assert.equal(bypassCodemap.status, 0, bypassCodemap.stderr);
    assert.match(bypassCodemap.stdout, /bypassed \(codemap/);

    const bypassGoal = runCli(["check-goal", path.join(ROOT, "examples", "example-goal.json")], envOn);
    assert.equal(bypassGoal.status, 3, `expected exit 3 when check-goal bypassed, got ${bypassGoal.status}`);
    assert.match(bypassGoal.stdout, /SHIP_LOCK_BYPASSED/);

    const explicitBypass = runCli(["check-goal", path.join(ROOT, "examples", "example-goal.json"), "--allow-bypass"], envOn);
    assert.equal(explicitBypass.status, 0, explicitBypass.stderr);
    assert.match(explicitBypass.stdout, /SHIP_LOCK_BYPASSED/);

    const forcedGoal = runCli(["check-goal", path.join(ROOT, "examples", "example-goal.json"), "--force"], envOn);
    assert.equal(forcedGoal.status, 2);
    assert.match(forcedGoal.stdout, /SHIP_LOCKED/);

    const onRes = runCli(["toggle", "on", "--reason", "restored"], envOn);
    assert.equal(onRes.status, 0, onRes.stderr);
    assert.match(onRes.stdout, /EFFTURBO_MODE=ON/);
    pass("toggle on/off/status + bypass");
  }

  // 9. Reproducible offline same-task A/B benchmark
  {
    const abJson = path.join(tmpDir, "ab-summary.json");
    const r = spawnSync(process.execPath, [path.join(ROOT, "scripts", "bench-ab.mjs"), "--json", abJson], {
      cwd: ROOT,
      encoding: "utf8"
    });
    assert.equal(r.status, 0, `bench-ab failed: ${r.stderr}\n${r.stdout}`);
    assert.match(r.stdout, /BENCH-AB PASS/);
    const data = JSON.parse(fs.readFileSync(abJson, "utf8"));
    assert.ok(data.arm_on.discovery_bytes < data.arm_off.discovery_bytes);
    assert.ok(data.arm_on.test_file_runs < data.arm_off.test_file_runs);
    pass("bench-ab same-task comparison");
  }

  // 10. Live A/B runner --dry-run sanity
  {
    const r = spawnSync(process.execPath, [path.join(ROOT, "scripts", "bench-ab-live.mjs"), "--dry-run"], {
      cwd: ROOT,
      encoding: "utf8"
    });
    assert.equal(r.status, 0, `bench-ab-live dry-run failed: ${r.stderr}\n${r.stdout}`);
    assert.match(r.stdout, /LIVE-AB DRYRUN READY/);
    pass("bench-ab-live --dry-run");
  }

  // 11. ui-smoke static server security hardening (sibling-prefix, traversal, symlink, malformed URI)
  {
    const webDir = path.join(tmpDir, "web");
    const secretDir = path.join(tmpDir, "web-secret"); // shares prefix with "web"!
    fs.mkdirSync(webDir, { recursive: true });
    fs.mkdirSync(secretDir, { recursive: true });
    fs.writeFileSync(path.join(webDir, "index.html"), "<h1>ok</h1>", "utf8");
    fs.writeFileSync(path.join(secretDir, "flag.txt"), "TOP_SECRET", "utf8");

    let hasSymlink = false;
    try {
      fs.symlinkSync(path.join(secretDir, "flag.txt"), path.join(webDir, "escape.txt"), "file");
      hasSymlink = true;
    } catch {
      // Unprivileged Windows setups without Developer Mode may disallow file symlinks.
    }

    assert.equal(resolveSafeStaticPath(webDir, "/index.html").status, 200);
    assert.equal(resolveSafeStaticPath(webDir, "/../web-secret/flag.txt").status, 403);
    assert.equal(resolveSafeStaticPath(webDir, "/%2e%2e/web-secret/flag.txt").status, 403);
    assert.equal(resolveSafeStaticPath(webDir, "/..\\web-secret\\flag.txt").status, 403);
    assert.equal(resolveSafeStaticPath(webDir, "/%ZZ").status, 400);
    assert.equal(resolveSafeStaticPath(webDir, "/missing.html").status, 404);
    if (hasSymlink) {
      assert.equal(resolveSafeStaticPath(webDir, "/escape.txt").status, 403);
    }

    const { server, port } = await startStaticServer(webDir);
    const rawReq = (reqPath) => new Promise((resolve, reject) => {
      const req = http.request({ host: "127.0.0.1", port, path: reqPath, method: "GET" }, (res) => {
        let body = "";
        res.on("data", (c) => { body += c; });
        res.on("end", () => resolve({ status: res.statusCode, body }));
      });
      req.on("error", reject);
      req.end();
    });
    try {
      assert.equal((await rawReq("/index.html")).status, 200);
      assert.equal((await rawReq("/../web-secret/flag.txt")).status, 403);
      assert.equal((await rawReq("/%2e%2e/web-secret/flag.txt")).status, 403);
      assert.equal((await rawReq("/%ZZ")).status, 400);
      assert.equal((await rawReq("/does-not-exist.html")).status, 404);
      if (hasSymlink) {
        assert.equal((await rawReq("/escape.txt")).status, 403);
      }
    } finally {
      await new Promise((r) => server.close(r));
    }
    pass("ui-smoke static server traversal & sibling-prefix hardening", hasSymlink ? "with symlink" : "no-symlink env");
  }

  // 12. Fault injection on check-goal (corrupt JSON + invalid schema fail closed)
  {
    const badJson = path.join(tmpDir, "corrupt.goal.json");
    fs.writeFileSync(badJson, "{ broken-json", "utf8");
    const r1 = runCli(["check-goal", badJson]);
    assert.equal(r1.status, 2, `expected exit 2 on corrupt JSON, got ${r1.status}`);
    assert.match(r1.stderr + r1.stdout, /GOAL INVALID/);

    const badSchema = path.join(tmpDir, "wrong-schema.goal.json");
    fs.writeFileSync(badSchema, JSON.stringify({ schema: "wrong/1", requirements: [] }), "utf8");
    const r2 = runCli(["check-goal", badSchema]);
    assert.equal(r2.status, 2, `expected exit 2 on wrong schema, got ${r2.status}`);
    assert.match(r2.stderr + r2.stdout, /GOAL SCHEMA ERROR/);

    const dupIds = path.join(tmpDir, "dup-ids.goal.json");
    fs.writeFileSync(dupIds, JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "dup-pipe",
      requirements: [
        { id: "REQ-01", title: "A", acceptance_check: "x", status: "VERIFIED", evidence: "ok" },
        { id: "REQ-01", title: "B", acceptance_check: "y", status: "VERIFIED", evidence: "ok" }
      ]
    }), "utf8");
    const r3 = runCli(["check-goal", dupIds]);
    assert.equal(r3.status, 2, `expected exit 2 on duplicate REQ IDs, got ${r3.status}`);
    assert.match(r3.stdout, /DUPLICATE_REQ_ID/);
    pass("check-goal corrupt JSON, invalid schema & duplicate-ID fault injection");
  }

  // 13. Adversarial Ship-Lock trust tests (self-waiver blocked, external SHA/HMAC waiver, --verify --strict)
  {
    const waiverHome = path.join(tmpDir, "waiver-home");
    const advWork = path.join(tmpDir, "adv-work");
    fs.mkdirSync(advWork, { recursive: true });
    const secret = "test-operator-secret-99";
    const wEnv = { EFFTURBO_HOME: waiverHome, EFFTURBO_WAIVER_SECRET: secret };
    const advGoalPath = path.join(advWork, "adversarial.goal.json");
    const advGoal = {
      schema: "agentops-goal/1",
      pipeline: "adv-pipe",
      project: "demo",
      human_outcome: "Verify strict ship-lock trust boundary.",
      distilled_by: "client_spec",
      updated_utc: "2026-12-14T00:00:00Z",
      requirements: [
        {
          id: "REQ-01",
          title: "Waived requirement",
          source: "client_spec",
          acceptance_check: "Must pass or hold valid external operator receipt",
          owner_turn: "t1",
          status: "WAIVED_BY_OPERATOR",
          evidence: ""
        },
        {
          id: "REQ-02",
          title: "Text-only declared requirement",
          source: "client_spec",
          acceptance_check: "Must run verify_cmd under --strict",
          owner_turn: "t1",
          status: "VERIFIED",
          evidence: "claimed ok without verify_cmd"
        }
      ]
    };
    fs.writeFileSync(advGoalPath, JSON.stringify(advGoal, null, 2) + "\n", "utf8");

    // Self-certified WAIVED_BY_OPERATOR without external receipt MUST fail closed
    const selfWaived = runCli(["check-goal", advGoalPath], wEnv);
    assert.equal(selfWaived.status, 2, `self-waived GOAL.json must lock: ${selfWaived.stdout}`);
    assert.match(selfWaived.stdout, /WAIVER_UNVERIFIED/);

    // Issue legitimate external receipt outside the repo
    const issue = runCli(
      ["waive", advGoalPath, "--req", "REQ-01", "--operator", "xel", "--reason", "accepted known edge case"],
      wEnv
    );
    assert.equal(issue.status, 0, issue.stderr + issue.stdout);
    assert.match(issue.stdout, /WAIVER ISSUED/);

    // Default check-goal accepts valid external waiver + declared REQ-02
    const okNonStrict = runCli(["check-goal", advGoalPath], wEnv);
    assert.equal(okNonStrict.status, 0, okNonStrict.stdout);
    assert.match(okNonStrict.stdout, /waived=1/);
    assert.match(okNonStrict.stdout, /declared=1/);

    // Under --verify --strict, declaration-only REQ-02 fails closed (must have verify_cmd)
    const strictFail = runCli(["check-goal", advGoalPath, "--verify", "--strict"], wEnv);
    assert.equal(strictFail.status, 2, strictFail.stdout);
    assert.match(strictFail.stdout, /REQ-02\(UNVERIFIED_DECLARATION_ONLY\)/);

    // Give REQ-02 a passing verify_cmd -> now --verify --strict passes!
    advGoal.requirements[1].verify_cmd = `"${process.execPath}" -e "process.exit(0)"`;
    fs.writeFileSync(advGoalPath, JSON.stringify(advGoal, null, 2) + "\n", "utf8");
    const strictPass = runCli(["check-goal", advGoalPath, "--verify", "--strict"], wEnv);
    assert.equal(strictPass.status, 0, strictPass.stdout);
    assert.match(strictPass.stdout, /machine=1, declared=0, waived=1/);

    // Wrong HMAC secret -> rejected
    const badSecret = runCli(["check-goal", advGoalPath], { EFFTURBO_HOME: waiverHome, EFFTURBO_WAIVER_SECRET: "wrong" });
    assert.equal(badSecret.status, 2, badSecret.stdout);
    assert.match(badSecret.stdout, /WAIVER_HMAC_INVALID/);

    // Tamper waived requirement's acceptance_check -> SHA mismatch locks ship gate
    advGoal.requirements[0].acceptance_check = "Weakened requirement after waiver";
    fs.writeFileSync(advGoalPath, JSON.stringify(advGoal, null, 2) + "\n", "utf8");
    const tampered = runCli(["check-goal", advGoalPath], wEnv);
    assert.equal(tampered.status, 2, tampered.stdout);
    assert.match(tampered.stdout, /WAIVER_HASH_MISMATCH/);

    pass("adversarial ship-lock waiver receipts & --strict verification");
  }

  // 14. Worker-1 security regressions: seal-goal, shell:false verify_cmd, CWD hijack, case dups, null JSON, flag order
  {
    const secHome = path.join(tmpDir, "sec-home");
    const secWork = path.join(tmpDir, "sec-work");
    fs.mkdirSync(secWork, { recursive: true });
    const secEnv = { EFFTURBO_HOME: secHome, EFFTURBO_WAIVER_SECRET: "seal-secret-42" };
    const sealGoalPath = path.join(secWork, "sealed.goal.json");
    const baseGoal = {
      schema: "agentops-goal/1",
      pipeline: "sec-pipe",
      requirements: [
        {
          id: "REQ-01",
          title: "Real test",
          acceptance_check: "Passes",
          status: "VERIFIED",
          evidence: "ok",
          verify_cmd: `"${process.execPath}" -e "process.exit(0)"`
        },
        {
          id: "REQ-02",
          title: "Waived item",
          acceptance_check: "Approved",
          status: "WAIVED_BY_OPERATOR",
          evidence: ""
        }
      ]
    };
    fs.writeFileSync(sealGoalPath, JSON.stringify(baseGoal, null, 2) + "\n", "utf8");

    // Unsealed fails under --require-seal
    assert.equal(runCli(["check-goal", "--verify", "--strict", "--require-seal", sealGoalPath], secEnv).status, 2);

    // Seal goal + waive REQ-02 -> passes even with flags BEFORE positional arg and MODE=off
    assert.equal(runCli(["seal-goal", sealGoalPath], secEnv).status, 0);
    assert.equal(runCli(["waive", sealGoalPath, "--req", "REQ-02", "--operator", "xel", "--reason", "ok"], secEnv).status, 0);
    const sealedPass = runCli(["check-goal", "--verify", "--strict", "--require-seal", sealGoalPath], { ...secEnv, EFFTURBO_MODE: "off" });
    assert.equal(sealedPass.status, 0, sealedPass.stdout + sealedPass.stderr);

    // --strict + --allow-bypass when EFFTURBO_MODE=off: --strict wins (rejects unverified bypass)
    const strictWinsOff = runCli(["check-goal", "--verify", "--strict", "--allow-bypass", sealGoalPath], { ...secEnv, EFFTURBO_MODE: "off" });
    assert.equal(strictWinsOff.status, 0, strictWinsOff.stdout + strictWinsOff.stderr);
    const strictBlocksBadGoalOff = runCli(["check-goal", "--verify", "--strict", "--allow-bypass", "--require-seal", path.join(secWork, "unsealed.goal.json")], (() => {
      fs.writeFileSync(path.join(secWork, "unsealed.goal.json"), JSON.stringify({ schema: "agentops-goal/1", pipeline: "unsealed-p", requirements: [{ id: "REQ-01", title: "x", acceptance_check: "y", status: "PENDING" }] }), "utf8");
      return { ...secEnv, EFFTURBO_MODE: "off" };
    })());
    assert.equal(strictBlocksBadGoalOff.status, 2);

    // Signed receipt rejected if secret is dropped (GOAL_SECRET_REQUIRED / WAIVER_SECRET_REQUIRED)
    const noSecret = runCli(["check-goal", "--verify", sealGoalPath], { EFFTURBO_HOME: secHome });
    assert.equal(noSecret.status, 2);
    assert.match(noSecret.stdout + noSecret.stderr, /GOAL_SECRET_REQUIRED|WAIVER_SECRET_REQUIRED/);

    // Unsigned waiver issued without secret fails closed under --strict
    const unsignedHome = path.join(tmpDir, "unsigned-home");
    assert.equal(runCli(["waive", sealGoalPath, "--req", "REQ-02", "--operator", "anon", "--reason", "unsigned"], { EFFTURBO_HOME: unsignedHome }).status, 0);
    const unsignedStrict = runCli(["check-goal", "--verify", "--strict", sealGoalPath], { EFFTURBO_HOME: unsignedHome });
    assert.equal(unsignedStrict.status, 2);
    assert.match(unsignedStrict.stdout, /WAIVER_SECRET_REQUIRED/);

    // Workspace-local --waiver-dir or --manifest-dir rejected under --strict
    const localWaiver = runCli(["check-goal", "--strict", "--waiver-dir", path.join(secWork, "w"), sealGoalPath], secEnv);
    assert.equal(localWaiver.status, 2);
    assert.match(localWaiver.stderr, /WAIVER_DIR_UNTRUSTED/);

    const localManifest = runCli(["check-goal", "--strict", "--manifest-dir", path.join(secWork, "m"), sealGoalPath], secEnv);
    assert.equal(localManifest.status, 2);
    assert.match(localManifest.stderr, /MANIFEST_DIR_UNTRUSTED/);

    // Wrong HMAC secret -> GOAL_HMAC_INVALID on sealed manifest
    const wrongManifestSecret = runCli(["check-goal", "--verify", "--strict", sealGoalPath], { EFFTURBO_HOME: secHome, EFFTURBO_WAIVER_SECRET: "wrong-secret" });
    assert.equal(wrongManifestSecret.status, 2);
    assert.match(wrongManifestSecret.stderr, /GOAL_HMAC_INVALID/);

    // Forged verify_cmd / deleted REQ caught by seal manifest
    const forged = JSON.parse(JSON.stringify(baseGoal));
    forged.requirements[0].verify_cmd = `"${process.execPath}" -e "process.exit(0)"`;
    forged.requirements.pop();
    const forgedPath = path.join(secWork, "forged.goal.json");
    fs.writeFileSync(forgedPath, JSON.stringify(forged, null, 2) + "\n", "utf8");
    const forgedRes = runCli(["check-goal", "--verify", "--strict", forgedPath], secEnv);
    assert.equal(forgedRes.status, 2);
    assert.match(forgedRes.stderr, /GOAL_MANIFEST_MISMATCH/);

    // Shell chaining injection & Windows CWD hijack blocked
    const injGoal = path.join(secWork, "inj.goal.json");
    fs.writeFileSync(injGoal, JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "inj-pipe",
      requirements: [{ id: "REQ-01", title: "Inj", acceptance_check: "x", status: "VERIFIED", evidence: "ok", verify_cmd: "node -v & echo pwned" }]
    }), "utf8");
    const injRes = runCli(["check-goal", "--verify", "--strict", injGoal], secEnv);
    assert.equal(injRes.status, 2);
    assert.match(injRes.stdout, /VERIFY_CMD_UNSAFE_SHELL/);

    const hijackExe = path.join(secWork, "definitelynotonpath999.cmd");
    fs.writeFileSync(hijackExe, "@echo HIJACKED\r\n@exit /b 0\r\n", "utf8");
    const hijackGoal = path.join(secWork, "hijack.goal.json");
    fs.writeFileSync(hijackGoal, JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "hijack-pipe",
      requirements: [{ id: "REQ-01", title: "Hijack", acceptance_check: "x", status: "VERIFIED", evidence: "ok", verify_cmd: "definitelynotonpath999" }]
    }), "utf8");
    const hijackRes = runCli(["check-goal", "--verify", "--strict", hijackGoal], secEnv);
    assert.equal(hijackRes.status, 2);
    assert.match(hijackRes.stdout, /VERIFY_CMD_NOT_FOUND/);

    // Case-variant duplicate REQ ID & JSON null & object evidence
    const caseGoal = path.join(secWork, "case.goal.json");
    fs.writeFileSync(caseGoal, JSON.stringify({
      schema: "agentops-goal/1",
      pipeline: "case-pipe",
      requirements: [
        { id: "REQ-01", title: "A", acceptance_check: "x", status: "VERIFIED", evidence: "ok" },
        { id: "req-01", title: "B", acceptance_check: "y", status: "VERIFIED", evidence: {} }
      ]
    }), "utf8");
    const caseRes = runCli(["check-goal", caseGoal], secEnv);
    assert.equal(caseRes.status, 2);
    assert.match(caseRes.stdout, /DUPLICATE_REQ_ID/);

    const nullGoal = path.join(secWork, "null.goal.json");
    fs.writeFileSync(nullGoal, "null", "utf8");
    const nullRes = runCli(["check-goal", nullGoal], secEnv);
    assert.equal(nullRes.status, 2);
    assert.match(nullRes.stderr, /GOAL SCHEMA ERROR/);

    pass("security regressions: seal-goal, shell:false verify_cmd, CWD hijack, case dups, null JSON");
  }

  // 15. Worker-4 cache soundness: depth-3 shared transitive deps, side-effect import, delete, git mv, untracked subdir, hub warm invalidation
  {
    const repo = path.join(tmpDir, "turbo-soundness");
    fs.mkdirSync(path.join(repo, "src"), { recursive: true });
    fs.mkdirSync(path.join(repo, "test"), { recursive: true });
    fs.mkdirSync(path.join(repo, "tools"), { recursive: true });
    fs.copyFileSync(path.join(ROOT, "skills", "fast-tests", "templates", "run-turbo-warm.mjs"), path.join(repo, "tools", "run-turbo-warm.mjs"));
    fs.writeFileSync(path.join(repo, "package.json"), JSON.stringify({ name: "turbo-soundness", type: "module" }) + "\n", "utf8");
    fs.writeFileSync(path.join(repo, "src", "deep.mjs"), "export const DEEP = 1;\n", "utf8");
    fs.writeFileSync(path.join(repo, "src", "leaf.mjs"), "import { DEEP } from './deep.mjs'; export const LEAF = DEEP;\n", "utf8");
    fs.writeFileSync(path.join(repo, "src", "mid.mjs"), "import { LEAF } from './leaf.mjs'; export const MID = LEAF;\n", "utf8");
    fs.writeFileSync(path.join(repo, "src", "side.mjs"), "globalThis.__SIDE = 42;\n", "utf8");
    fs.writeFileSync(path.join(repo, "test", "a.test.mjs"), "import test from 'node:test'; import assert from 'node:assert/strict'; import { MID } from '../src/mid.mjs'; import '../src/side.mjs'; test('a', () => { assert.equal(MID, 1); assert.equal(globalThis.__SIDE, 42); });\n", "utf8");
    fs.writeFileSync(path.join(repo, "test", "b.test.mjs"), "import test from 'node:test'; import assert from 'node:assert/strict'; import { MID } from '../src/mid.mjs'; test('b', () => assert.equal(MID, 1));\n", "utf8");

    const g = (a) => spawnSync("git", a, { cwd: repo, encoding: "utf8", windowsHide: true });
    assert.equal(g(["init", "-q", "-b", "main"]).status, 0);
    g(["config", "user.name", "test"]);
    g(["config", "user.email", "test@example.invalid"]);
    assert.equal(g(["add", "."]).status, 0);
    assert.equal(g(["commit", "-q", "-m", "init"]).status, 0);

    const cacheF = path.join(tmpDir, "turbo-soundness-cache.json");
    const runT = (tArgs = []) => spawnSync(process.execPath, ["tools/run-turbo-warm.mjs", ...tArgs], {
      cwd: repo,
      encoding: "utf8",
      env: { ...process.env, TURBO_CACHE_FILE: cacheF }
    });

    assert.equal(runT(["--full"]).status, 0);

    // Edit depth-3 shared transitive dep -> BOTH a and b must re-run & fail in --impacted and warm
    fs.writeFileSync(path.join(repo, "src", "deep.mjs"), "export const DEEP = 999;\n", "utf8");
    const rDeepImp = runT(["--impacted"]);
    assert.equal(rDeepImp.status, 1);
    assert.match(rDeepImp.stdout, /ran=2/);
    const rDeepWarm = runT([]);
    assert.equal(rDeepWarm.status, 1);
    assert.match(rDeepWarm.stdout, /ran=2/);

    // Restore deep.mjs, re-warm, then break side-effect import -> must select a.test.mjs & fail
    fs.writeFileSync(path.join(repo, "src", "deep.mjs"), "export const DEEP = 1;\n", "utf8");
    assert.equal(runT(["--full"]).status, 0);
    fs.writeFileSync(path.join(repo, "src", "side.mjs"), "globalThis.__SIDE = 0;\n", "utf8");
    const rSide = runT(["--impacted"]);
    assert.equal(rSide.status, 1);
    assert.match(rSide.stdout, /ran=1/);

    // Delete side.mjs -> --impacted must still select a.test.mjs and fail (no ran=0 false green)
    fs.unlinkSync(path.join(repo, "src", "side.mjs"));
    const rDel = runT(["--impacted"]);
    assert.equal(rDel.status, 1);
    assert.match(rDel.stdout, /ran=1/);

    // Restore clean repo and warm, then test new nested untracked dir test/sub/new.test.mjs + hub edit in warm
    g(["checkout", "--", "."]);
    assert.equal(runT(["--full"]).status, 0);
    fs.mkdirSync(path.join(repo, "test", "nested"), { recursive: true });
    fs.writeFileSync(path.join(repo, "test", "nested", "new.test.mjs"), "import test from 'node:test'; import assert from 'node:assert/strict'; test('fail', () => assert.fail('caught'));\n", "utf8");
    const rNewDir = runT(["--impacted"]);
    assert.equal(rNewDir.status, 1);
    assert.match(rNewDir.stdout, /ran=1/);
    fs.rmSync(path.join(repo, "test", "nested"), { recursive: true, force: true });

    // Edit package.json in default warm mode -> must invalidate ALL tests (ran=2, skipped=0), never cache-hit!
    fs.writeFileSync(path.join(repo, "package.json"), JSON.stringify({ name: "turbo-soundness", type: "commonjs", version: "1.0.1" }) + "\n", "utf8");
    const rHubWarm = runT([]);
    assert.equal(rHubWarm.status, 0, rHubWarm.stdout + rHubWarm.stderr);
    assert.match(rHubWarm.stdout, /ran=2/);
    assert.match(rHubWarm.stdout, /skipped=0/);

    pass("warm-cache soundness: depth-3 shared deps, side-effect import, delete, nested dir, hub invalidation");
  }

  console.log(`PORTABLE TESTS PASS | ${passed}/${passed} assertions passed`);
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
