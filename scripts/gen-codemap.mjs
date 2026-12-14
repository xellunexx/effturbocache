#!/usr/bin/env node
// AgentOps Universal Zero-Dep Codemap Generator (JS/TS/Python/PowerShell)
// Usage: node gen-codemap.mjs --root <repoPath> --out <CODEMAP.md> [--max-bytes 24000]
// Produces a compact, deterministic symbol/route/table/import index with exact line numbers
// so worker agents do 1 surgical read instead of 30-60 blind file scans.
import fs from 'node:fs';
import path from 'node:path';

const args = process.argv.slice(2);
function getArg(flag, fallback = '') {
  const i = args.indexOf(flag);
  return (i >= 0 && i + 1 < args.length) ? args[i + 1] : fallback;
}

const rootDir = path.resolve(getArg('--root', process.cwd()));
const outPath = getArg('--out', '');
const maxBytes = Math.max(4000, Number(getArg('--max-bytes', '28000')));

const SKIP_DIRS = new Set([
  '.git', '.devin', 'node_modules', 'dist', 'build', '.venv', 'venv', '__pycache__',
  '.next', '.vite', 'coverage', 'target', 'vendor', 'webroot', 'crawl', 'img', 'assets/fonts',
  'vm-backups', 'synchro-data', 'backups', 'out', 'trash'
]);
const CODE_EXTS = new Set(['.js', '.mjs', '.cjs', '.ts', '.tsx', '.jsx', '.py', '.ps1']);

function walk(dir, acc = []) {
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return acc; }
  entries.sort((a, b) => a.name.localeCompare(b.name));
  for (const e of entries) {
    if (SKIP_DIRS.has(e.name)) continue;
    const full = path.join(dir, e.name);
    const rel = path.relative(rootDir, full).replace(/\\/g, '/');
    if (SKIP_DIRS.has(rel)) continue;
    if (e.isDirectory()) {
      walk(full, acc);
    } else if (e.isFile()) {
      const ext = path.extname(e.name).toLowerCase();
      if (!CODE_EXTS.has(ext)) continue;
      if (e.name.endsWith('.min.js') || e.name.endsWith('.d.ts')) continue;
      // Skip giant generated data dumps (> 250 KB)
      const st = fs.statSync(full);
      if (st.size > 250000) continue;
      acc.push({ full, rel, ext, size: st.size });
    }
  }
  return acc;
}

function scanFile(file) {
  const text = fs.readFileSync(file.full, 'utf8');
  const lines = text.split(/\r?\n/);
  const symbols = [];
  const routes = [];
  const tables = [];
  const imports = new Set();

  for (let i = 0; i < lines.length; i++) {
    const ln = lines[i];
    const lineNo = i + 1;

    if (file.ext === '.py') {
      let m = ln.match(/^\s*(?:async\s+)?def\s+([A-Za-z_]\w*)\s*\(/);
      if (m && !m[1].startsWith('__')) symbols.push(`${m[1]}@${lineNo}`);
      m = ln.match(/^\s*class\s+([A-Za-z_]\w*)/);
      if (m) symbols.push(`class:${m[1]}@${lineNo}`);
      m = ln.match(/@(?:app|bp|router)\.(?:route|get|post|put|patch|delete)\(\s*['"]([^'"]+)['"]/i);
      if (m) routes.push(`${m[1]}@${lineNo}`);
      m = ln.match(/^\s*(?:from|import)\s+([A-Za-z_][\w.]*)/);
      if (m && !m[1].startsWith('_')) imports.add(m[1].split('.')[0]);
    } else if (file.ext === '.ps1') {
      const m = ln.match(/^\s*function\s+([A-Za-z_][\w-]*)/i);
      if (m) symbols.push(`${m[1]}@${lineNo}`);
    } else {
      // JS / TS / JSX / TSX
      let m = ln.match(/^(?:export\s+(?:default\s+)?)?(?:async\s+)?function\s+([A-Za-z_$]\w*)\s*\(/);
      if (m) symbols.push(`${m[1]}@${lineNo}`);
      m = ln.match(/^(?:export\s+(?:default\s+)?)?(?:abstract\s+)?class\s+([A-Za-z_$]\w*)/);
      if (m) symbols.push(`class:${m[1]}@${lineNo}`);
      m = ln.match(/^export\s+(?:type|interface)\s+([A-Za-z_$]\w*)/);
      if (m) symbols.push(`type:${m[1]}@${lineNo}`);
      m = ln.match(/^(?:export\s+)?(?:const|let)\s+([A-Za-z_$]\w*)\s*(?::[^=]+)?=\s*(?:async\s*)?(?:\([^)]*\)|[A-Za-z_$]\w*)\s*=>/);
      if (m) {
        symbols.push(`${m[1]}@${lineNo}`);
      } else {
        m = ln.match(/^export\s+(?:const|let)\s+([A-Za-z_$]\w*)\s*=/);
        if (m) symbols.push(`${m[1]}@${lineNo}`);
      }
      m = ln.match(/^\s{2,4}(?:(?:public|private|protected|static|readonly|override|async)\s+)*([A-Za-z_$]\w*)\s*\([^)]*\)\s*(?::\s*[^{]+)?\{/);
      if (m && !/^(?:if|for|while|switch|catch|constructor)$/.test(m[1])) symbols.push(`.${m[1]}@${lineNo}`);
      m = ln.match(/^\s*(?:app|router|r)\.(get|post|put|patch|delete)\(\s*['"`]([^'"`]+)['"`]/i);
      if (m) routes.push(`${m[1].toUpperCase()} ${m[2]}@${lineNo}`);
      m = ln.match(/pathname\s*===\s*['"`](\/[^'"`]*)['"`]/);
      if (m) routes.push(`ROUTE ${m[1]}@${lineNo}`);
      m = ln.match(/CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([A-Za-z_]\w*)/i);
      if (m) tables.push(`${m[1]}@${lineNo}`);
      m = ln.match(/(?:from|require\s*\(|import\s*\(|import\s+)\s*['"](\.[^'"]+)['"]/);
      if (m) imports.add(m[1]);
    }
  }

  return {
    rel: file.rel,
    lines: lines.length,
    isTest: /(?:^|\/)(?:test[s]?\/|__tests__\/|.*\.test\.|.*\.spec\.|test_.*|.*_test\.py$)/.test(file.rel),
    symbols,
    routes,
    tables,
    imports: Array.from(imports).slice(0, 8),
  };
}

const t0 = performance.now();
const files = walk(rootDir);
const scanned = files.map(scanFile);
const prodFiles = scanned.filter((f) => !f.isTest);
const testFiles = scanned.filter((f) => f.isTest);

const out = [];
out.push(`# CODEMAP | ${path.basename(rootDir)}`);
out.push(`> Auto-generated by \`gen-codemap.mjs\` (source=${prodFiles.length} files, tests=${testFiles.length} files). Regex-based start \`@line\` navigation hints (not a full AST index).`);
out.push('');

// Tables index (if any)
const allTables = prodFiles.flatMap((f) => f.tables.map((t) => `${t} (${f.rel})`));
if (allTables.length > 0) {
  out.push(`## SQL Tables (${allTables.length})`);
  out.push(allTables.join(', '));
  out.push('');
}

// Routes index (if any)
const allRoutes = prodFiles.flatMap((f) => f.routes.map((r) => `- \`${r}\` — \`${f.rel}\``));
if (allRoutes.length > 0) {
  out.push(`## HTTP Routes (${allRoutes.length})`);
  out.push(...allRoutes.slice(0, 120));
  if (allRoutes.length > 120) out.push(`- ... (+${allRoutes.length - 120} more routes)`);
  out.push('');
}

// Production files & symbols
out.push(`## Source Files & Symbols (${prodFiles.length})`);
for (const f of prodFiles) {
  const syms = f.symbols.length > 0 ? f.symbols.slice(0, 14).join(', ') + (f.symbols.length > 14 ? ` (+${f.symbols.length - 14})` : '') : '(script/data)';
  const imps = f.imports.length > 0 ? ` | deps: ${f.imports.join(', ')}` : '';
  out.push(`- \`${f.rel}\` (${f.lines}L): ${syms}${imps}`);
}
out.push('');

// Compact test file list
if (testFiles.length > 0) {
  out.push(`## Test Files (${testFiles.length})`);
  out.push(testFiles.map((f) => `\`${f.rel}\`(${f.lines}L)`).join(', '));
  out.push('');
}

let rendered = out.join('\n');
let truncated = false;
if (Buffer.byteLength(rendered, 'utf8') > maxBytes) {
  truncated = true;
  const warn = `> WARNING: TRUNCATED at ${maxBytes}B — map is incomplete; missing symbols do NOT mean absent.\n`;
  const nl = rendered.indexOf('\n');
  if (nl >= 0) {
    rendered = rendered.slice(0, nl + 1) + warn + rendered.slice(nl + 1);
  } else {
    rendered = warn + rendered;
  }
  const suffix = `\n\n... [TRUNCATED at --max-bytes=${maxBytes}; map is incomplete]\n`;
  const maxBody = Math.max(0, maxBytes - Buffer.byteLength(suffix, 'utf8'));
  const buf = Buffer.from(rendered, 'utf8');
  rendered = buf.subarray(0, maxBody).toString('utf8') + suffix;
}

const ms = (performance.now() - t0).toFixed(1);
if (outPath) {
  const absOut = path.resolve(outPath);
  fs.mkdirSync(path.dirname(absOut), { recursive: true });
  const tmpOut = `${absOut}.tmp.${process.pid}`;
  fs.writeFileSync(tmpOut, rendered, 'utf8');
  fs.renameSync(tmpOut, absOut);
  console.log(`CODEMAP OK | out=${outPath} | prod=${prodFiles.length} | tests=${testFiles.length} | routes=${allRoutes.length} | tables=${allTables.length} | truncated=${truncated} | bytes=${Buffer.byteLength(rendered, 'utf8')} | wall=${ms}ms`);
} else {
  process.stdout.write(rendered);
}
