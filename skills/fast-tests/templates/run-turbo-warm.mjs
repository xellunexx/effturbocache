// AgentOps Rule J5/J7/J8 Reusable 3-Tier Warm-Cache & Impacted Test Runner (zero dependencies).
// Modes:
//   --impacted              Tier 1: run ONLY test files whose transitive local import closure touches git-changed/untracked files.
//   (default)               Tier 1 warm: skip unchanged previously-passing test files via SHA-256 closure cache (<1s warm).
//   --full | TURBO_NO_CACHE=1  Tier 2 Closing: run 100% of test files fresh (zero cache skips).
// Isolates // @load-sensitive files in a quiet concurrency=1 tail wave; sets PRIORITY_BELOW_NORMAL.
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const args = process.argv.slice(2);
const forceFull = args.includes('--full') || process.env.TURBO_NO_CACHE === '1';
const impactedOnly = !forceFull && args.includes('--impacted');
const repoRoot = process.cwd();
const testDir = path.join(repoRoot, process.env.TURBO_TEST_DIR || 'test');
const cachePath = process.env.TURBO_CACHE_FILE || path.join(os.tmpdir(), `agentops-turbo-${createHash('sha1').update(repoRoot).digest('hex').slice(0, 12)}.json`);
const concurrency = Math.max(1, Number(process.env.TURBO_CONCURRENCY || 10));
const HUB_BASENAMES = new Set(['package.json', 'package-lock.json', 'tsconfig.json', 'db.js', 'schema.sql']);

const fileHashCache = new Map();
const depGraphCache = new Map();

function normAbs(p) {
  return path.resolve(p).replace(/\\/g, '/').toLowerCase();
}

function shaFile(absPath) {
  if (fileHashCache.has(absPath)) return fileHashCache.get(absPath);
  const h = createHash('sha256').update(fs.readFileSync(absPath)).digest('hex').slice(0, 16);
  fileHashCache.set(absPath, h);
  return h;
}

function resolveLocal(fromFile, spec) {
  if (!spec.startsWith('.')) return null;
  const base = path.resolve(path.dirname(fromFile), spec);
  const candidates = [base, `${base}.mjs`, `${base}.js`, `${base}.cjs`, `${base}.ts`, `${base}.json`, path.join(base, 'index.mjs'), path.join(base, 'index.js')];
  for (const c of candidates) {
    if (fs.existsSync(c) && fs.statSync(c).isFile()) return c;
  }
  return null;
}

function collectDeps(entryAbs, visited = new Set()) {
  if (visited.has(entryAbs)) return visited;
  visited.add(entryAbs);
  if (depGraphCache.has(entryAbs)) {
    for (const d of depGraphCache.get(entryAbs)) visited.add(d);
    return visited;
  }
  const src = fs.readFileSync(entryAbs, 'utf8');
  const direct = new Set();
  const re = /(?:from\s+|import\s*\(|require\s*\()\s*['"]([^'"]+)['"]/g;
  let m;
  while ((m = re.exec(src)) !== null) {
    const target = resolveLocal(entryAbs, m[1]);
    if (target) {
      direct.add(target);
      collectDeps(target, visited);
    }
  }
  depGraphCache.set(entryAbs, direct);
  return visited;
}

function closureHash(absTest, depsArr) {
  const h = createHash('sha256');
  h.update(process.version);
  for (const d of depsArr) h.update(`${d}:${shaFile(d)}\n`);
  return h.digest('hex').slice(0, 24);
}

function getChangedAbsSet() {
  const changed = new Set();
  try {
    const out = execFileSync('git', ['status', '--porcelain'], { cwd: repoRoot, encoding: 'utf8', windowsHide: true });
    for (const line of out.split(/\r?\n/)) {
      if (line.length < 4) continue;
      let rel = line.slice(3).trim();
      if (rel.includes(' -> ')) rel = rel.split(' -> ').pop().trim();
      rel = rel.replace(/^"|"$/g, '');
      const abs = path.resolve(repoRoot, rel);
      if (fs.existsSync(abs) && fs.statSync(abs).isFile()) changed.add(normAbs(abs));
    }
    return { ok: true, changed };
  } catch {
    return { ok: false, changed: new Set() };
  }
}

function findTestFiles(dir, acc = []) {
  const skip = new Set(['node_modules', '.git', 'dist', 'build', '.venv', 'venv']);
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (skip.has(ent.name)) continue;
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) findTestFiles(full, acc);
    else if (ent.isFile() && /\.(test|spec)\.(mjs|js)$/.test(ent.name)) acc.push(full);
  }
  return acc;
}

const allFiles = findTestFiles(testDir).sort();

let prevCache = {};
if (!forceFull && fs.existsSync(cachePath)) {
  try { prevCache = JSON.parse(fs.readFileSync(cachePath, 'utf8')); } catch { prevCache = {}; }
}

const gitRes = impactedOnly ? getChangedAbsSet() : { ok: true, changed: new Set() };
const changedSet = gitRes.changed;
const fallbackFull = impactedOnly && !gitRes.ok;
const hubTouched = impactedOnly && gitRes.ok && Array.from(changedSet).some((p) => HUB_BASENAMES.has(path.basename(p)));

const toRunParallel = [];
const toRunTail = [];
const currentHashes = {};
let skipped = 0;

for (const abs of allFiles) {
  const rel = path.relative(repoRoot, abs).replace(/\\/g, '/');
  const depsArr = Array.from(collectDeps(abs)).sort();
  const ch = closureHash(abs, depsArr);
  currentHashes[rel] = ch;

  if (impactedOnly) {
    if (!fallbackFull && !hubTouched) {
      const hits = depsArr.some((d) => changedSet.has(normAbs(d)));
      if (!hits) {
        skipped++;
        continue;
      }
    }
  } else if (!forceFull && prevCache[rel] === ch) {
    skipped++;
    continue;
  }

  const head = fs.readFileSync(abs, 'utf8').slice(0, 512);
  if (head.includes('@load-sensitive')) toRunTail.push(rel);
  else toRunParallel.push(rel);
}

function runWave(label, files, conc) {
  return new Promise((resolve) => {
    if (files.length === 0) return resolve(0);
    const t0 = performance.now();
    const child = spawn(process.execPath, ['--test', `--test-concurrency=${conc}`, ...files], {
      cwd: repoRoot,
      env: process.env,
      stdio: 'inherit',
      windowsHide: true,
    });
    if (child.pid && os.constants?.priority?.PRIORITY_BELOW_NORMAL !== undefined) {
      try { os.setPriority(child.pid, os.constants.priority.PRIORITY_BELOW_NORMAL); } catch {}
    }
    child.on('error', () => resolve(1));
    child.on('close', (code) => {
      const sec = ((performance.now() - t0) / 1000).toFixed(2);
      console.log(`[turbo-warm] ${label}: files=${files.length} conc=${conc} exit=${code ?? 1} wall=${sec}s`);
      resolve(code ?? 1);
    });
  });
}

const t0 = performance.now();
const c1 = await runWave('wave1-parallel', toRunParallel, concurrency);
const c2 = await runWave('wave2-tail', toRunTail, 1);
const exitCode = c1 !== 0 ? c1 : c2;

if (exitCode === 0 && !impactedOnly) {
  fs.writeFileSync(cachePath, JSON.stringify(currentHashes, null, 2));
}
const mode = forceFull ? 'full' : (impactedOnly ? (fallbackFull ? 'impacted-git-fallback' : (hubTouched ? 'impacted-hub' : 'impacted')) : 'warm');
const wall = ((performance.now() - t0) / 1000).toFixed(2);
console.log(`TURBO-WARM: mode=${mode} ran=${toRunParallel.length + toRunTail.length} skipped=${skipped} total=${allFiles.length} wall=${wall}s`);
process.exit(exitCode);
