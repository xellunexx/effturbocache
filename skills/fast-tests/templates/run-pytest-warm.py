#!/usr/bin/env python3
"""AgentOps Rule J7/J8 Reusable 3-Tier Warm-Cache & Impacted Pytest Runner.

Zero extra dependencies for the runner itself; uses optional pytest-xdist (-n auto) when installed
and automatically falls back to sequential pytest execution otherwise.

Modes:
  --impacted               Tier 1: AST-graph reverse-import selection over git-changed files (<1-5s).
  (default)                Tier 1 warm: SHA-256 closure cache in %TEMP% skipping unchanged passing test files.
  --full | TURBO_NO_CACHE=1 Tier 2 Closing: run 100% of test files fresh (parallel with xdist if installed).
"""
import ast
import hashlib
import importlib.util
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


def build_module_index(root: Path) -> dict[str, set[Path]]:
    idx: dict[str, set[Path]] = {}
    search_bases = [root]
    src_root = root / "src"
    if src_root.is_dir():
        search_bases.append(src_root)
    for p in root.rglob("*.py"):
        parts = set(p.parts)
        if parts & {".venv", "venv", "__pycache__", ".git", "node_modules", "build", "dist"}:
            continue
        resolved = p.resolve()
        for base in search_bases:
            try:
                rel = p.relative_to(base).with_suffix("")
            except ValueError:
                continue
            mod = ".".join(rel.parts)
            if mod.endswith(".__init__"):
                mod = mod[:-9]
            if mod:
                idx.setdefault(mod, set()).add(resolved)
            if len(rel.parts) > 1:
                idx.setdefault(rel.parts[-1], set()).add(resolved)
    return idx


def direct_imports(py_file: Path, mod_index: dict[str, set[Path]], root: Path) -> set[Path]:
    deps: set[Path] = set()
    try:
        tree = ast.parse(py_file.read_text(encoding="utf-8", errors="ignore"))
    except SyntaxError:
        return deps
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and getattr(node, "level", 0) > 0:
            base_dir = py_file.parent
            for _ in range(node.level - 1):
                base_dir = base_dir.parent
            if node.module:
                target_base = base_dir / node.module.replace(".", "/")
                for cand in (target_base.with_suffix(".py"), target_base / "__init__.py"):
                    if cand.is_file():
                        deps.add(cand.resolve())
            for a in node.names:
                if a.name == "*":
                    continue
                target_sub = base_dir / a.name
                for cand in (target_sub.with_suffix(".py"), target_sub / "__init__.py"):
                    if cand.is_file():
                        deps.add(cand.resolve())
            init_py = base_dir / "__init__.py"
            if init_py.is_file():
                deps.add(init_py.resolve())
            continue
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
                    deps.update(mod_index[cand])
                    break
    return deps


def closure(entry: Path, mod_index: dict, direct_memo: dict, root: Path) -> list:
    visited = set()
    stack = [entry.resolve()]
    while stack:
        cur = stack.pop()
        if cur in visited:
            continue
        visited.add(cur)
        if cur not in direct_memo:
            direct_memo[cur] = direct_imports(cur, mod_index, root)
        for nxt in direct_memo[cur]:
            if nxt not in visited:
                stack.append(nxt)
    return sorted(visited, key=norm)


def git_changed(root: Path) -> tuple[bool, set[str]]:
    changed: set[str] = set()
    try:
        out = subprocess.check_output(["git", "status", "--porcelain", "-uall"], cwd=str(root), text=True)
        for line in out.splitlines():
            if len(line) < 4:
                continue
            body = line[3:].strip()
            parts = body.split(" -> ") if " -> " in body else [body]
            for raw in parts:
                rel = raw.strip().strip('"')
                if rel:
                    changed.add(norm((root / rel).resolve()))
        return True, changed
    except Exception:
        return False, set()


def discover_hub_files(root: Path, test_root: Path) -> list[Path]:
    hubs: list[Path] = []
    for cand in [root / "pyproject.toml", root / "pytest.ini", root / "requirements.txt", root / "setup.cfg", root / "conftest.py", test_root / "conftest.py"]:
        if cand.is_file():
            r = cand.resolve()
            if r not in hubs:
                hubs.append(r)
    return sorted(hubs, key=norm)


def main() -> int:
    args = sys.argv[1:]
    force_full = ("--full" in args) or (os.environ.get("TURBO_NO_CACHE") == "1")
    impacted = (not force_full) and ("--impacted" in args)
    extra = [a for a in args if a not in ("--full", "--impacted")]

    root = Path.cwd().resolve()
    test_root = root / os.environ.get("TURBO_TEST_DIR", "tests")
    if not test_root.exists():
        test_root = root
    found: set[Path] = set()
    for pat in ("test_*.py", "*_test.py"):
        for p in test_root.rglob(pat):
            if not (set(p.parts) & {".venv", "venv", "__pycache__", ".git"}):
                found.add(p.resolve())
    test_files = sorted(found, key=norm)
    if not test_files:
        print("PYTEST-WARM: no test_*.py or *_test.py files found", file=sys.stderr)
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
    hub_files = discover_hub_files(root, test_root)
    sha_memo, direct_memo = {}, {}
    if impacted:
        git_ok, changed_set = git_changed(root)
    else:
        git_ok, changed_set = True, set()
    fallback_full = impacted and not git_ok
    hub_touched = impacted and git_ok and any(Path(c).name in HUB_FILES for c in changed_set)

    to_run = []
    current_hashes = {}
    skipped = 0
    for tf in test_files:
        rel = str(tf.relative_to(root)).replace("\\", "/")
        deps = closure(tf, mod_index, direct_memo, root)
        h = hashlib.sha256(sys.version.encode())
        for hf in hub_files:
            h.update(f"hub:{norm(hf)}:{sha_file(hf, sha_memo)}\n".encode())
        for d in deps:
            h.update(f"{norm(d)}:{sha_file(d, sha_memo)}\n".encode())
        ch = h.hexdigest()[:24]
        current_hashes[rel] = ch

        if impacted:
            if not fallback_full and not hub_touched and not any(norm(d) in changed_set for d in deps):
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
        has_xdist = importlib.util.find_spec("xdist") is not None
        cmd = [sys.executable, "-m", "pytest", "-q", "-p", "no:cacheprovider"]
        if len(to_run) > 1 and has_xdist and workers not in ("0", "1", "off"):
            cmd += ["-n", workers, "--dist", "loadfile"]
        cmd += extra + to_run
    if rc == 0 and to_run:
        rc = subprocess.call(cmd, cwd=str(root))
    if rc == 0 and not impacted:
        cache_path.write_text(json.dumps(current_hashes, indent=2), encoding="utf-8")

    mode = "full" if force_full else ("impacted-git-fallback" if fallback_full else ("impacted-hub" if hub_touched else ("impacted" if impacted else "warm")))
    print(f"PYTEST-WARM: mode={mode} ran={len(to_run)} skipped={skipped} total={len(test_files)} wall={time.perf_counter()-t0:.2f}s")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
