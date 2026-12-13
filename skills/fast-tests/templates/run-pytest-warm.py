#!/usr/bin/env python3
"""AgentOps Rule J7/J8 Reusable 3-Tier Warm-Cache & Impacted Pytest Runner (zero extra deps).

Modes:
  --impacted               Tier 1: AST-graph reverse-import selection over git-changed files (<1-5s).
  (default)                Tier 1 warm: SHA-256 closure cache in %TEMP% skipping unchanged passing test files.
  --full | TURBO_NO_CACHE=1 Tier 2 Closing: run 100% of test files fresh in parallel (-n auto --dist loadfile).
"""
import ast
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HUB_FILES = {"conftest.py", "pyproject.toml", "pytest.ini", "requirements.txt", "models.py", "db.py", "database.py"}


def norm(p: Path) -> str:
    return str(p.resolve()).replace("\\", "/").lower()


def sha_file(p: Path, memo: dict) -> str:
    k = norm(p)
    if k not in memo:
        memo[k] = hashlib.sha256(p.read_bytes()).hexdigest()[:16]
    return memo[k]


def build_module_index(root: Path) -> dict:
    idx = {}
    for p in root.rglob("*.py"):
        parts = set(p.parts)
        if parts & {".venv", "venv", "__pycache__", ".git", "node_modules", "build", "dist"}:
            continue
        rel = p.relative_to(root).with_suffix("")
        mod = ".".join(rel.parts)
        if mod.endswith(".__init__"):
            mod = mod[:-9]
        idx[mod] = p.resolve()
        if len(rel.parts) > 1:
            idx[rel.parts[-1]] = idx.get(rel.parts[-1], p.resolve())
    return idx


def direct_imports(py_file: Path, mod_index: dict) -> set:
    deps = set()
    try:
        tree = ast.parse(py_file.read_text(encoding="utf-8", errors="ignore"))
    except SyntaxError:
        return deps
    for node in ast.walk(tree):
        names = []
        if isinstance(node, ast.Import):
            names = [a.name for a in node.names]
        elif isinstance(node, ast.ImportFrom) and node.module:
            names = [node.module] + [f"{node.module}.{a.name}" for a in node.names if a.name != "*"]
        for name in names:
            parts = name.split(".")
            for i in range(len(parts), 0, -1):
                cand = ".".join(parts[:i])
                if cand in mod_index:
                    deps.add(mod_index[cand])
                    break
    return deps


def closure(entry: Path, mod_index: dict, direct_memo: dict) -> list:
    visited = set()
    stack = [entry.resolve()]
    while stack:
        cur = stack.pop()
        if cur in visited:
            continue
        visited.add(cur)
        if cur not in direct_memo:
            direct_memo[cur] = direct_imports(cur, mod_index)
        for nxt in direct_memo[cur]:
            if nxt not in visited:
                stack.append(nxt)
    return sorted(visited, key=norm)


def git_changed(root: Path) -> set:
    changed = set()
    try:
        out = subprocess.check_output(["git", "status", "--porcelain"], cwd=str(root), text=True)
        for line in out.splitlines():
            if len(line) < 4:
                continue
            rel = line[3:].strip().split(" -> ")[-1].strip().strip('"')
            p = (root / rel).resolve()
            if p.is_file():
                changed.add(norm(p))
    except Exception:
        pass
    return changed


def main() -> int:
    args = sys.argv[1:]
    force_full = ("--full" in args) or (os.environ.get("TURBO_NO_CACHE") == "1")
    impacted = (not force_full) and ("--impacted" in args)
    extra = [a for a in args if a not in ("--full", "--impacted")]

    root = Path.cwd().resolve()
    test_root = root / os.environ.get("TURBO_TEST_DIR", "tests")
    if not test_root.exists():
        test_root = root
    test_files = sorted(
        p.resolve()
        for p in test_root.rglob("test_*.py")
        if not (set(p.parts) & {".venv", "venv", "__pycache__", ".git"})
    )
    if not test_files:
        print("PYTEST-WARM: no test_*.py files found", file=sys.stderr)
        return 1

    cache_key = hashlib.sha1(norm(root).encode()).hexdigest()[:12]
    cache_path = Path(os.environ.get("TURBO_CACHE_FILE") or (Path(tempfile.gettempdir()) / f"agentops-pytest-warm-{cache_key}.json"))
    prev_cache = {}
    if not force_full and cache_path.exists():
        try:
            prev_cache = json.loads(cache_path.read_text(encoding="utf-8"))
        except Exception:
            prev_cache = {}

    mod_index = build_module_index(root)
    sha_memo, direct_memo = {}, {}
    changed_set = git_changed(root) if impacted else set()
    hub_touched = impacted and any(Path(c).name in HUB_FILES for c in changed_set)

    to_run = []
    current_hashes = {}
    skipped = 0
    for tf in test_files:
        rel = str(tf.relative_to(root)).replace("\\", "/")
        deps = closure(tf, mod_index, direct_memo)
        h = hashlib.sha256(sys.version.encode())
        for d in deps:
            h.update(f"{norm(d)}:{sha_file(d, sha_memo)}\n".encode())
        ch = h.hexdigest()[:24]
        current_hashes[rel] = ch

        if impacted and not hub_touched:
            if not any(norm(d) in changed_set for d in deps):
                skipped += 1
                continue
        elif not force_full and prev_cache.get(rel) == ch:
            skipped += 1
            continue
        to_run.append(rel)

    t0 = time.perf_counter()
    rc = 0
    if to_run:
        workers = os.environ.get("PYTEST_WORKERS", "auto")
        cmd = [sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider"]
        if len(to_run) > 1:
            cmd += ["-n", workers, "--dist", "loadfile"]
        cmd += extra + to_run
        rc = subprocess.call(cmd, cwd=str(root))
    if rc == 0 and not impacted:
        cache_path.write_text(json.dumps(current_hashes, indent=2), encoding="utf-8")

    mode = "full" if force_full else ("impacted-hub" if hub_touched else ("impacted" if impacted else "warm"))
    print(f"PYTEST-WARM: mode={mode} ran={len(to_run)} skipped={skipped} total={len(test_files)} wall={time.perf_counter()-t0:.2f}s")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
