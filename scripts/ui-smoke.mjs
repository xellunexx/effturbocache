#!/usr/bin/env node
// AgentOps Angle #4: Headless Playwright UI Visual & Runtime Smoke Gate (Rule J1 + Rule K1 compliant).
// Starts an ephemeral 127.0.0.1:0 static server, renders each route on Desktop (1440x900) & Mobile (390x844),
// saves screenshots into --out, and asserts: HTTP 200, 0 pageerrors, 0 console.errors, 0 failed local requests,
// optional 0 external hotlinks (--no-external), and zero horizontal overflow (scrollWidth <= innerWidth + 2).
// Usage: node ui-smoke.mjs --dir <webroot> --out <screensDir> --routes /index.html,/uslugi.html [--no-external]
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const MIME = {
  '.html': 'text/html; charset=utf-8', '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp',
  '.woff2': 'font/woff2', '.woff': 'font/woff', '.ico': 'image/x-icon', '.pdf': 'application/pdf',
};

function isInsideRoot(rootReal, targetPath) {
  const rel = path.relative(rootReal, targetPath);
  return rel !== '..' && !rel.startsWith('..' + path.sep) && !path.isAbsolute(rel);
}

export function resolveSafeStaticPath(rootDir, rawUrl) {
  let decoded;
  try {
    decoded = decodeURIComponent(String(rawUrl || '/').split('?')[0]);
  } catch {
    return { status: 400, error: 'Bad Request' };
  }
  if (decoded.includes('\0')) return { status: 400, error: 'Bad Request' };

  const normalized = decoded.replace(/\\/g, '/');
  let rel = normalized.replace(/^\/+/, '');
  if (!rel || rel.endsWith('/')) rel += 'index.html';

  let rootReal;
  try {
    rootReal = fs.realpathSync(path.resolve(rootDir));
  } catch {
    return { status: 404, error: 'Not Found' };
  }

  const candidate = path.resolve(rootReal, rel);
  if (!isInsideRoot(rootReal, candidate)) {
    return { status: 403, error: 'Forbidden' };
  }

  let finalPath = candidate;
  if (fs.existsSync(finalPath) && fs.statSync(finalPath).isDirectory()) {
    finalPath = path.join(finalPath, 'index.html');
  }
  if (!fs.existsSync(finalPath)) {
    return { status: 404, error: 'Not Found' };
  }

  let finalReal;
  try {
    finalReal = fs.realpathSync(finalPath);
  } catch {
    return { status: 404, error: 'Not Found' };
  }
  if (!isInsideRoot(rootReal, finalReal) || !fs.statSync(finalReal).isFile()) {
    return { status: 403, error: 'Forbidden' };
  }
  return { status: 200, filePath: finalReal };
}

export function startStaticServer(root) {
  return new Promise((resolve, reject) => {
    const server = http.createServer((req, res) => {
      const checked = resolveSafeStaticPath(root, req.url || '/');
      if (checked.status !== 200) {
        res.writeHead(checked.status, { 'Content-Type': 'text/plain; charset=utf-8' });
        res.end(checked.error);
        return;
      }
      const ext = path.extname(checked.filePath).toLowerCase();
      res.writeHead(200, { 'Content-Type': MIME[ext] || 'application/octet-stream' });
      fs.createReadStream(checked.filePath).pipe(res);
    });
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
  });
}

async function loadPlaywright() {
  const candidates = ['playwright', 'playwright-core'];
  const req = createRequire(import.meta.url);
  for (const mod of candidates) {
    try { return await import(mod); } catch {}
    try { return req(mod); } catch {}
  }
  const globalRoots = [
    path.join(process.env.APPDATA || '', 'npm', 'node_modules'),
    path.join(process.env.USERPROFILE || '', 'AppData', 'Local', 'Author Software', 'nvm', 'installs', 'v22.23.3', 'node_modules'),
  ];
  for (const gr of globalRoots) {
    for (const mod of candidates) {
      const p = path.join(gr, mod);
      if (fs.existsSync(p)) {
        try { return req(p); } catch {}
      }
    }
  }
  throw new Error('Playwright not found in Node path (try python Playwright or npm i -g playwright)');
}

async function main() {
  const args = process.argv.slice(2);
  const getArg = (flag, fallback = '') => {
    const i = args.indexOf(flag);
    return (i >= 0 && i + 1 < args.length) ? args[i + 1] : fallback;
  };
  const serveDir = path.resolve(getArg('--dir', process.cwd()));
  const outDir = path.resolve(getArg('--out', path.join(process.cwd(), 'ui-smoke-out')));
  const routesArg = getArg('--routes', '/index.html');
  const routes = routesArg.split(',').map((r) => r.trim()).filter(Boolean).map((r) => (r.startsWith('/') ? r : '/' + r));
  const noExternal = args.includes('--no-external');

  fs.mkdirSync(outDir, { recursive: true });
  const { server, port } = await startStaticServer(serveDir);
  const baseUrl = `http://127.0.0.1:${port}`;
  let browser;
  const failures = [];
  let totalChecks = 0;

  try {
    const pw = await loadPlaywright();
    browser = await pw.chromium.launch({ headless: true });
    const viewports = [
      { name: 'desktop', width: 1440, height: 900 },
      { name: 'mobile', width: 390, height: 844 },
    ];

    for (const vp of viewports) {
      const context = await browser.newContext({ viewport: { width: vp.width, height: vp.height } });
      const page = await context.newPage();
      try {
        for (const route of routes) {
          totalChecks++;
          const pageErrors = [];
          const consoleErrors = [];
          const badRequests = [];
          const externalRequests = [];

          const onPageErr = (e) => pageErrors.push(String(e));
          const onConsole = (m) => { if (m.type() === 'error') consoleErrors.push(m.text()); };
          const onResp = (r) => {
            const u = r.url();
            if (u.startsWith(baseUrl)) {
              if (r.status() >= 400 && !u.endsWith('/favicon.ico')) badRequests.push(`${r.status()} ${u.slice(baseUrl.length)}`);
            } else if (u.startsWith('http://') || u.startsWith('https://')) {
              externalRequests.push(u);
            }
          };
          page.on('pageerror', onPageErr);
          page.on('console', onConsole);
          page.on('response', onResp);

          const resp = await page.goto(baseUrl + route, { waitUntil: 'networkidle', timeout: 15000 });
          const status = resp ? resp.status() : 0;
          const metrics = await page.evaluate(() => ({
            scrollW: document.documentElement.scrollWidth,
            innerW: window.innerWidth,
            brokenImgs: Array.from(document.images).filter((im) => im.complete && im.naturalWidth === 0).map((im) => im.getAttribute('src')),
          }));

          const slug = route.replace(/[^a-z0-9]+/gi, '_').replace(/^_|_$/g, '') || 'home';
          await page.screenshot({ path: path.join(outDir, `${slug}-${vp.name}.png`), fullPage: false });

          page.off('pageerror', onPageErr);
          page.off('console', onConsole);
          page.off('response', onResp);

          if (status !== 200) failures.push(`${route} [${vp.name}] HTTP ${status}`);
          if (pageErrors.length) failures.push(`${route} [${vp.name}] pageerror: ${pageErrors[0]}`);
          if (consoleErrors.length) failures.push(`${route} [${vp.name}] console.error: ${consoleErrors[0]}`);
          if (badRequests.length) failures.push(`${route} [${vp.name}] failed local reqs: ${badRequests.slice(0, 3).join(', ')}`);
          if (metrics.brokenImgs.length) failures.push(`${route} [${vp.name}] broken images: ${metrics.brokenImgs.slice(0, 3).join(', ')}`);
          if (metrics.scrollW > metrics.innerW + 2) failures.push(`${route} [${vp.name}] horizontal overflow: scrollW=${metrics.scrollW} > innerW=${metrics.innerW}`);
          if (noExternal && externalRequests.length) failures.push(`${route} [${vp.name}] external hotlinks: ${externalRequests.slice(0, 3).join(', ')}`);
        }
      } finally {
        await context.close();
      }
    }
  } finally {
    if (browser) await browser.close();
    await new Promise((r) => server.close(r));
  }

  if (failures.length > 0) {
    console.error(`UI-SMOKE FAIL | checks=${totalChecks} | failures=${failures.length} | screens=${outDir}`);
    for (const f of failures.slice(0, 20)) console.error(`  - ${f}`);
    process.exit(1);
  }
  console.log(`UI-SMOKE OK | routes=${routes.length} | checks=${totalChecks} | failures=0 | screens=${outDir}`);
  process.exit(0);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main();
}
