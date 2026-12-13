#!/usr/bin/env node
/**
 * Reproducible local micro-benchmark for EffTurboCache's portable layer.
 * Runs locally with zero external dependencies and leaves zero temp files behind.
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { performance } from "node:perf_hooks";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const CLI = path.join(ROOT, "bin", "effturbocache.mjs");

function median(nums) {
  const s = [...nums].sort((a, b) => a - b);
  return s[Math.floor(s.length / 2)] || 0;
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "effturbo-bench-"));

try {
  // 1. Codemap latency on this repository
  const mapOut = path.join(tmpDir, "CODEMAP.md");
  const cmTimes = [];
  for (let i = 0; i < 3; i++) {
    const t0 = performance.now();
    const r = spawnSync(process.execPath, [CLI, "codemap", "--root", ROOT, "--out", mapOut], { encoding: "utf8" });
    if (r.status !== 0) throw new Error(`codemap failed: ${r.stderr}`);
    cmTimes.push(performance.now() - t0);
  }
  const mapBytes = fs.statSync(mapOut).size;

  // 2. GOAL.json check latency
  const goalPath = path.join(ROOT, "examples", "example-goal.json");
  const goalTimes = [];
  for (let i = 0; i < 3; i++) {
    const t0 = performance.now();
    spawnSync(process.execPath, [CLI, "check-goal", goalPath], { encoding: "utf8" });
    goalTimes.push(performance.now() - t0);
  }

  // 3. FTS5 recall latency over 100 synthetic entries on a persistent stdio session
  const ftsLatencies = await new Promise((resolve, reject) => {
    const memHome = path.join(tmpDir, "mem-bench");
    const child = spawn(process.execPath, [CLI, "mcp-mem"], {
      cwd: ROOT,
      env: { ...process.env, EFFTURBO_HOME: memHome, EFFTURBO_DISABLE_OLLAMA: "1" },
      stdio: ["pipe", "pipe", "pipe"]
    });
    const pending = new Map();
    let buf = "";
    const latencies = [];

    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => {
      buf += chunk;
      let idx;
      while ((idx = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, idx).trim();
        buf = buf.slice(idx + 1);
        if (!line) continue;
        const msg = JSON.parse(line);
        const cb = pending.get(msg.id);
        if (cb) {
          pending.delete(msg.id);
          cb(msg);
        }
      }
    });
    child.on("error", reject);

    let nextId = 1;
    function rpc(method, params) {
      const id = nextId++;
      return new Promise((res) => {
        pending.set(id, res);
        child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
      });
    }

    (async () => {
      await rpc("initialize", {});
      for (let i = 0; i < 100; i++) {
        await rpc("tools/call", {
          name: "rig_remember",
          arguments: {
            project: "bench",
            kind: "lesson",
            title: `Bench rule ${i}`,
            body: `Token kwcache_marker_${i} verifies FTS5 BM25 recall latency cleanly.`
          }
        });
      }
      for (let q = 0; q < 20; q++) {
        const t0 = performance.now();
        const resp = await rpc("tools/call", {
          name: "rig_recall",
          arguments: { project: "bench", query: `kwcache_marker_${q * 5}` }
        });
        const dt = performance.now() - t0;
        const parsed = JSON.parse(resp.result.content[0].text);
        if (!Array.isArray(parsed.memories) || parsed.memories.length < 1) throw new Error(`Missing bench recall hit for q=${q}`);
        latencies.push(dt);
      }
      child.stdin.end();
      child.on("close", () => resolve(latencies));
    })().catch(reject);
  });

  console.log("=== EffTurboCache Reproducible Local Micro-Benchmark ===");
  console.log(`codemap (this repo, median of 3 CLI spawns): ${median(cmTimes).toFixed(1)} ms | output=${mapBytes} B`);
  console.log(`check-goal (median of 3 CLI spawns):          ${median(goalTimes).toFixed(1)} ms`);
  console.log(`rig-mem FTS5 recall (100 rows, 20 queries):   median=${median(ftsLatencies).toFixed(2)} ms | max=${Math.max(...ftsLatencies).toFixed(2)} ms (over stdio RPC)`);
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
