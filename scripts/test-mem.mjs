#!/usr/bin/env node
/**
 * Cross-platform runner for mcp/rig-mem/test_rig_mem.py.
 * Probes python3 / python executables that support sqlite3 FTS5 before executing.
 */
import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const TEST_FILE = path.join(ROOT, "mcp", "rig-mem", "test_rig_mem.py");

function findPython() {
  const candidates = process.platform === "win32" ? ["python", "python3", "py"] : ["python3", "python"];
  for (const cmd of candidates) {
    const args = cmd === "py" ? ["-3", "-c", "import sqlite3; con=sqlite3.connect(':memory:'); con.execute('CREATE VIRTUAL TABLE t USING fts5(x)'); print('OK')"] : ["-c", "import sqlite3; con=sqlite3.connect(':memory:'); con.execute('CREATE VIRTUAL TABLE t USING fts5(x)'); print('OK')"];
    const r = spawnSync(cmd, args, { encoding: "utf8", windowsHide: true });
    if (r.status === 0 && (r.stdout || "").includes("OK")) {
      return { cmd, prefix: cmd === "py" ? ["-3"] : [] };
    }
  }
  return null;
}

const py = findPython();
if (!py) {
  console.error("FAIL: No Python 3 runtime with SQLite FTS5 found.");
  process.exit(1);
}

const res = spawnSync(py.cmd, [...py.prefix, TEST_FILE], {
  cwd: ROOT,
  stdio: "inherit",
  windowsHide: true
});
process.exit(res.status ?? 1);
