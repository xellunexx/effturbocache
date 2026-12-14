"""effturbocache-mem: Portable zero-LLM SQLite + FTS5 MCP memory server for AI coding rigs."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import sqlite3
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
CONFIG_PATH = Path(os.environ.get("RIG_MEM_CONFIG", str(HERE / "config.json")))

VALID_KINDS = ("ruling", "gotcha", "ambush", "ship", "env", "lesson", "summary")

SCHEMA_SQL = """
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA busy_timeout=15000;

CREATE TABLE IF NOT EXISTS memories (
    id TEXT PRIMARY KEY,
    project TEXT NOT NULL,
    kind TEXT NOT NULL CHECK(kind IN ('ruling','gotcha','ambush','ship','env','lesson','summary')),
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    tags_json TEXT NOT NULL DEFAULT '[]',
    ref_sha TEXT NOT NULL DEFAULT '',
    ref_path TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    active INTEGER NOT NULL DEFAULT 1
);

CREATE INDEX IF NOT EXISTS idx_memories_proj_kind ON memories(project, kind, active);
CREATE INDEX IF NOT EXISTS idx_memories_updated ON memories(updated_at DESC);

CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
    title,
    body,
    tags_json,
    project,
    kind,
    content='memories',
    content_rowid='rowid'
);

CREATE TRIGGER IF NOT EXISTS memories_ai AFTER INSERT ON memories BEGIN
    INSERT INTO memories_fts(rowid, title, body, tags_json, project, kind)
    VALUES (new.rowid, new.title, new.body, new.tags_json, new.project, new.kind);
END;

CREATE TRIGGER IF NOT EXISTS memories_ad AFTER DELETE ON memories BEGIN
    INSERT INTO memories_fts(memories_fts, rowid, title, body, tags_json, project, kind)
    VALUES ('delete', old.rowid, old.title, old.body, old.tags_json, old.project, old.kind);
END;

CREATE TRIGGER IF NOT EXISTS memories_au AFTER UPDATE ON memories BEGIN
    INSERT INTO memories_fts(memories_fts, rowid, title, body, tags_json, project, kind)
    VALUES ('delete', old.rowid, old.title, old.body, old.tags_json, old.project, old.kind);
    INSERT INTO memories_fts(rowid, title, body, tags_json, project, kind)
    VALUES (new.rowid, new.title, new.body, new.tags_json, new.project, new.kind);
END;
"""


def _now_iso() -> str:
    return dt.datetime.now().astimezone().replace(microsecond=0).isoformat()


def load_config() -> dict[str, Any]:
    home_dir = Path(os.environ.get("EFFTURBO_HOME", str(Path.home() / ".effturbocache")))
    cfg: dict[str, Any] = {
        "db_path": str(home_dir / "rig.sqlite3"),
        "consolidation": {
            "primary_model": "gemini-4-hydrogen-low",
            "fallback_model": "claude-sonnet-5-5-low",
            "local_ollama_fallback": True,
            "deterministic_fallback": True,
        },
    }
    if CONFIG_PATH.is_file():
        loaded = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        if loaded.get("db_path"):
            cfg["db_path"] = str(loaded["db_path"])
        if isinstance(loaded.get("consolidation"), dict):
            cfg["consolidation"].update(loaded["consolidation"])
    env_db = os.environ.get("RIG_MEM_DB", "").strip()
    if env_db:
        cfg["db_path"] = env_db
    return cfg


def open_db(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(str(db_path), timeout=15.0, isolation_level=None)
    con.row_factory = sqlite3.Row
    con.executescript(SCHEMA_SQL)
    return con


def _mem_id(project: str, kind: str, title: str) -> str:
    raw = f"{project.strip().lower()}|{kind.strip().lower()}|{title.strip().lower()}"
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:16]


def _row_to_dict(r: sqlite3.Row) -> dict[str, Any]:
    return {
        "id": r["id"],
        "project": r["project"],
        "kind": r["kind"],
        "title": r["title"],
        "body": r["body"],
        "tags": json.loads(r["tags_json"]),
        "ref_sha": r["ref_sha"],
        "ref_path": r["ref_path"],
        "created_at": r["created_at"],
        "updated_at": r["updated_at"],
        "active": bool(r["active"]),
    }


def _begin_immediate(con: sqlite3.Connection) -> None:
    import time

    deadline = time.monotonic() + 15.0
    while True:
        try:
            con.execute("BEGIN IMMEDIATE")
            return
        except sqlite3.OperationalError as exc:
            if "locked" not in str(exc).lower() or time.monotonic() >= deadline:
                raise
            time.sleep(0.01)


def tool_remember(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    project = str(args.get("project", "")).strip().lower() or "global"
    kind = str(args.get("kind", "")).strip().lower()
    if kind not in VALID_KINDS:
        raise ValueError(f"Invalid kind '{kind}'; expected one of {VALID_KINDS}")
    title = str(args.get("title", "")).strip()
    body = str(args.get("body", "")).strip()
    if not title or not body:
        raise ValueError("title and body are required")
    mode = str(args.get("mode", "upsert") or "upsert").strip().lower()
    if mode not in ("upsert", "create", "update"):
        raise ValueError("mode must be one of 'upsert', 'create', 'update'")
    allow_duplicate = bool(args.get("allow_duplicate", False))
    tags = [str(t).strip() for t in (args.get("tags") or []) if str(t).strip()]
    ref_sha = str(args.get("ref_sha", "") or "").strip()
    ref_path = str(args.get("ref_path", "") or "").strip()
    mid = _mem_id(project, kind, title)
    now = _now_iso()

    _begin_immediate(con)
    try:
        existing = con.execute("SELECT id, active FROM memories WHERE id = ?", (mid,)).fetchone()
        replaced = False
        status = "saved"
        if mode == "create":
            if existing is not None:
                if not allow_duplicate:
                    raise ValueError(
                        f"Memory collision for ({project}, {kind}, {title!r}); pass mode='update'/'upsert' to replace or allow_duplicate=True to keep both"
                    )
                mid = hashlib.sha256(
                    f"{project}|{kind}|{title}|{now}|{os.urandom(8).hex()}".encode("utf-8")
                ).hexdigest()[:16]
                status = "created_duplicate"
            else:
                status = "created"
        elif mode == "update":
            if existing is None:
                raise ValueError(
                    f"Memory not found for ({project}, {kind}, {title!r}); pass mode='create' or mode='upsert'"
                )
            replaced = True
            status = "updated"
        else:
            replaced = existing is not None
            status = "saved"

        con.execute(
            """
            INSERT INTO memories(id, project, kind, title, body, tags_json, ref_sha, ref_path, created_at, updated_at, active)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
            ON CONFLICT(id) DO UPDATE SET
                body=excluded.body,
                tags_json=excluded.tags_json,
                ref_sha=CASE WHEN excluded.ref_sha <> '' THEN excluded.ref_sha ELSE memories.ref_sha END,
                ref_path=CASE WHEN excluded.ref_path <> '' THEN excluded.ref_path ELSE memories.ref_path END,
                updated_at=excluded.updated_at,
                active=1
            """,
            (mid, project, kind, title, body, json.dumps(tags), ref_sha, ref_path, now, now),
        )
        row = con.execute("SELECT * FROM memories WHERE id = ?", (mid,)).fetchone()
        con.execute("COMMIT")
    except Exception:
        try:
            con.execute("ROLLBACK")
        except sqlite3.Error:
            pass
        raise
    return {"status": status, "replaced": replaced, "memory": _row_to_dict(row)}


def tool_recall(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    query = str(args.get("query", "")).strip()
    project = str(args.get("project", "") or "").strip().lower()
    kind = str(args.get("kind", "") or "").strip().lower()
    limit = max(1, min(int(args.get("limit", 10)), 50))

    if not query:
        return tool_list(con, {"project": project, "kind": kind, "limit": limit})

    where = ["m.active = 1"]
    params: list[Any] = [query]
    if project:
        where.append("m.project = ?")
        params.append(project)
    if kind:
        where.append("m.kind = ?")
        params.append(kind)
    params.append(limit)

    sql_fts = f"""
        SELECT m.*, bm25(memories_fts) AS score
        FROM memories_fts
        JOIN memories m ON m.rowid = memories_fts.rowid
        WHERE memories_fts MATCH ? AND {' AND '.join(where)}
        ORDER BY score ASC, m.updated_at DESC
        LIMIT ?
    """
    try:
        rows = con.execute(sql_fts, params).fetchall()
        mode = "fts5_bm25"
    except sqlite3.OperationalError:
        rows = []
        mode = "like_fallback"

    if not rows:
        mode = "like_fallback"
        terms = [t for t in query.replace('"', " ").split() if t]
        like_where = ["active = 1"]
        like_params: list[Any] = []
        if project:
            like_where.append("project = ?")
            like_params.append(project)
        if kind:
            like_where.append("kind = ?")
            like_params.append(kind)
        for term in terms[:6]:
            pat = f"%{term}%"
            like_where.append("(title LIKE ? OR body LIKE ? OR tags_json LIKE ? OR ref_path LIKE ?)")
            like_params.extend([pat, pat, pat, pat])
        like_params.append(limit)
        rows = con.execute(
            f"SELECT * FROM memories WHERE {' AND '.join(like_where)} ORDER BY updated_at DESC LIMIT ?",
            like_params,
        ).fetchall()

    return {
        "mode": mode,
        "count": len(rows),
        "memories": [_row_to_dict(r) for r in rows],
    }


def tool_list(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    project = str(args.get("project", "") or "").strip().lower()
    kind = str(args.get("kind", "") or "").strip().lower()
    limit = max(1, min(int(args.get("limit", 20)), 100))
    where = ["active = 1"]
    params: list[Any] = []
    if project:
        where.append("project = ?")
        params.append(project)
    if kind:
        where.append("kind = ?")
        params.append(kind)
    params.append(limit)
    rows = con.execute(
        f"SELECT * FROM memories WHERE {' AND '.join(where)} ORDER BY updated_at DESC LIMIT ?",
        params,
    ).fetchall()
    return {"count": len(rows), "memories": [_row_to_dict(r) for r in rows]}


def tool_ship_record(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    project = str(args.get("project", "")).strip().lower()
    commit_sha = str(args.get("commit_sha", "")).strip()
    target = str(args.get("target", "")).strip()
    live_url = str(args.get("live_url", "") or "").strip()
    notes = str(args.get("notes", "") or "").strip()
    if not project or not commit_sha or not target:
        raise ValueError("project, commit_sha, and target are required")
    title = f"SHIP {commit_sha[:8]} -> {target}"
    parts = [f"commit={commit_sha}", f"target={target}"]
    if live_url:
        parts.append(f"url={live_url}")
    if notes:
        parts.append(f"notes={notes}")
    return tool_remember(
        con,
        {
            "project": project,
            "kind": "ship",
            "title": title,
            "body": " | ".join(parts),
            "tags": ["ship", target],
            "ref_sha": commit_sha,
            "ref_path": live_url,
        },
    )


def tool_ambush_log(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    project = str(args.get("project", "")).strip().lower()
    test_file = str(args.get("test_file", "")).strip()
    symbol = str(args.get("symbol", "")).strip()
    cause = str(args.get("cause", "")).strip()
    resolution = str(args.get("resolution", "")).strip()
    if not project or not test_file or not cause or not resolution:
        raise ValueError("project, test_file, cause, and resolution are required")
    title = f"AMBUSH {test_file} :: {symbol or 'suite'}"
    body = f"Cause: {cause} | Resolution: {resolution}"
    return tool_remember(
        con,
        {
            "project": project,
            "kind": "ambush",
            "title": title,
            "body": body,
            "tags": ["ambush", "rule-i", symbol] if symbol else ["ambush", "rule-i"],
            "ref_path": test_file,
        },
    )


def _deterministic_summary(project: str, rows: list[sqlite3.Row]) -> str:
    grouped: dict[str, list[str]] = {}
    for r in rows:
        grouped.setdefault(r["kind"], []).append(f"- {r['title']}: {r['body']}")
    lines = [f"Consolidated {len(rows)} entries for '{project}' ({_now_iso()}):"]
    for k in ("ruling", "ambush", "gotcha", "ship", "env", "lesson"):
        if k in grouped:
            lines.append(f"[{k.upper()}]")
            lines.extend(grouped[k][:10])
    return "\n".join(lines)


def _try_low_llm_consolidation(
    cfg: dict[str, Any], project: str, prompt: str, allow_external: bool = False
) -> tuple[str | None, str]:
    cons = cfg.get("consolidation", {})
    primary = str(cons.get("primary_model", "gemini-2.5-flash"))
    fallback = str(cons.get("fallback_model", "claude-haiku-4-5"))
    external_allowed = bool(
        allow_external
        or cons.get("allow_external_llm", False)
        or os.environ.get("EFFTURBO_ALLOW_EXTERNAL_LLM", "").strip() == "1"
    )

    if external_allowed:
        gemini_key = os.environ.get("GEMINI_API_KEY", "").strip() or os.environ.get("GOOGLE_API_KEY", "").strip()
        if gemini_key:
            try:
                api_model = primary if "gemini" in primary else "gemini-2.5-flash"
                url = f"https://generativelanguage.googleapis.com/v1beta/models/{api_model}:generateContent"
                req = urllib.request.Request(
                    url,
                    data=json.dumps({"contents": [{"parts": [{"text": prompt}]}]}).encode("utf-8"),
                    headers={"Content-Type": "application/json", "x-goog-api-key": gemini_key},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=8) as resp:
                    data = json.loads(resp.read().decode("utf-8"))
                    txt = data["candidates"][0]["content"]["parts"][0]["text"].strip()
                    if txt:
                        return txt, f"primary:{primary}"
            except Exception:
                pass

        anth_key = os.environ.get("ANTHROPIC_API_KEY", "").strip()
        if anth_key:
            try:
                url = "https://api.anthropic.com/v1/messages"
                req = urllib.request.Request(
                    url,
                    data=json.dumps(
                        {
                            "model": fallback,
                            "max_tokens": 500,
                            "messages": [{"role": "user", "content": prompt}],
                        }
                    ).encode("utf-8"),
                    headers={
                        "Content-Type": "application/json",
                        "x-api-key": anth_key,
                        "anthropic-version": "2023-06-01",
                    },
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=8) as resp:
                    data = json.loads(resp.read().decode("utf-8"))
                    txt = "".join(b.get("text", "") for b in data.get("content", [])).strip()
                    if txt:
                        return txt, f"fallback:{fallback}"
            except Exception:
                pass

    use_ollama = bool(cons.get("local_ollama_fallback", True)) and os.environ.get("EFFTURBO_DISABLE_OLLAMA", "").strip() != "1"
    if use_ollama:
        ollama_url = os.environ.get("EFFTURBO_OLLAMA_URL", "").strip() or str(
            cons.get("ollama_url", "http://127.0.0.1:11434/api/generate")
        )
        ollama_model = os.environ.get("EFFTURBO_OLLAMA_MODEL", "").strip() or str(
            cons.get("ollama_model", "qwen3.5:4b")
        )
        try:
            req = urllib.request.Request(
                ollama_url,
                data=json.dumps({"model": ollama_model, "prompt": prompt, "stream": False}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=3) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                txt = str(data.get("response", "")).strip()
                if txt:
                    return txt, f"local_ollama:{ollama_model}"
        except Exception:
            pass

    return None, "deterministic_zero_llm"


def tool_consolidate(con: sqlite3.Connection, cfg: dict[str, Any], args: dict[str, Any]) -> dict[str, Any]:
    project = str(args.get("project", "")).strip().lower() or "global"
    limit = max(1, min(int(args.get("limit", 30)), 100))
    allow_external = bool(args.get("allow_external_llm", False))
    rows = con.execute(
        "SELECT * FROM memories WHERE active = 1 AND project = ? AND kind <> 'summary' ORDER BY updated_at DESC LIMIT ?",
        (project, limit),
    ).fetchall()
    if not rows:
        return {"status": "empty", "project": project, "count": 0}
    raw_lines = "\n".join(f"[{r['kind']}] {r['title']}: {r['body']}" for r in rows)
    prompt = f"Summarize into concise durable engineering bullets for {project} (preserve all SHAs, URLs, paths, rule codes):\n{raw_lines}"
    summary_text, backend = _try_low_llm_consolidation(cfg, project, prompt, allow_external=allow_external)
    if not summary_text:
        summary_text = _deterministic_summary(project, rows)
    saved = tool_remember(
        con,
        {
            "project": project,
            "kind": "summary",
            "title": f"DIGEST {project}",
            "body": summary_text,
            "tags": ["consolidated", backend],
        },
    )
    return {"status": "consolidated", "backend": backend, "entries_summarized": len(rows), "summary": saved["memory"]}


def tool_backup(con: sqlite3.Connection, db_path: Path, args: dict[str, Any]) -> dict[str, Any]:
    dest_raw = str(args.get("dest_path", "") or "").strip()
    if not dest_raw:
        raise ValueError("dest_path is required")
    dest = Path(dest_raw).expanduser().resolve()
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp_dest = dest.parent / f".{dest.name}.tmp-{os.getpid()}-{os.urandom(4).hex()}"
    dst_con = sqlite3.connect(str(tmp_dest), timeout=15.0, isolation_level=None)
    try:
        con.backup(dst_con)
        chk = dst_con.execute("PRAGMA integrity_check").fetchone()[0]
        if chk != "ok":
            raise RuntimeError(f"Backup integrity check failed: {chk}")
    finally:
        dst_con.close()
    os.replace(str(tmp_dest), str(dest))
    digest = hashlib.sha256(dest.read_bytes()).hexdigest()
    return {
        "status": "backed_up",
        "source_db": str(db_path),
        "dest_path": str(dest),
        "bytes": dest.stat().st_size,
        "sha256": digest,
        "integrity": "ok",
    }


def tool_export(con: sqlite3.Connection, args: dict[str, Any]) -> dict[str, Any]:
    dest_raw = str(args.get("dest_path", "") or "").strip()
    if not dest_raw:
        raise ValueError("dest_path is required")
    include_inactive = bool(args.get("include_inactive", False))
    dest = Path(dest_raw).expanduser().resolve()
    dest.parent.mkdir(parents=True, exist_ok=True)
    where = "" if include_inactive else "WHERE active = 1"
    rows = con.execute(f"SELECT * FROM memories {where} ORDER BY created_at ASC, id ASC").fetchall()
    memories = [_row_to_dict(r) for r in rows]
    payload = {
        "schema": "effturbocache-mem-export/1",
        "exported_at": _now_iso(),
        "count": len(memories),
        "memories": memories,
    }
    encoded = (json.dumps(payload, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    tmp_dest = dest.parent / f".{dest.name}.tmp-{os.getpid()}-{os.urandom(4).hex()}"
    tmp_dest.write_bytes(encoded)
    os.replace(str(tmp_dest), str(dest))
    return {
        "status": "exported",
        "dest_path": str(dest),
        "count": len(memories),
        "sha256": hashlib.sha256(encoded).hexdigest(),
    }


def tool_restore(con: sqlite3.Connection, db_path: Path, args: dict[str, Any]) -> dict[str, Any]:
    src_raw = str(args.get("source_path", "") or "").strip()
    if not src_raw:
        raise ValueError("source_path is required")
    src = Path(src_raw).expanduser().resolve()
    if not src.is_file():
        raise ValueError(f"source_path not found: {src}")

    if src.suffix.lower() == ".json":
        mode = str(args.get("mode", "merge") or "merge").strip().lower()
        if mode not in ("merge", "replace"):
            raise ValueError("JSON restore mode must be 'merge' or 'replace'")
        data = json.loads(src.read_text(encoding="utf-8"))
        if data.get("schema") != "effturbocache-mem-export/1" or not isinstance(data.get("memories"), list):
            raise ValueError("Invalid export JSON schema; expected effturbocache-mem-export/1")
        _begin_immediate(con)
        try:
            if mode == "replace":
                con.execute("DELETE FROM memories")
            restored = 0
            for item in data["memories"]:
                kind = str(item.get("kind", "")).strip().lower()
                if kind not in VALID_KINDS:
                    raise ValueError(f"Invalid kind in export: {kind!r}")
                mid = str(item.get("id") or _mem_id(str(item.get("project", "global")), kind, str(item.get("title", ""))))
                tags_json = json.dumps([str(t) for t in (item.get("tags") or [])])
                created_at = str(item.get("created_at") or _now_iso())
                updated_at = str(item.get("updated_at") or created_at)
                active = 1 if item.get("active", True) else 0
                con.execute(
                    """
                    INSERT INTO memories(id, project, kind, title, body, tags_json, ref_sha, ref_path, created_at, updated_at, active)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        project=excluded.project,
                        kind=excluded.kind,
                        title=excluded.title,
                        body=excluded.body,
                        tags_json=excluded.tags_json,
                        ref_sha=excluded.ref_sha,
                        ref_path=excluded.ref_path,
                        updated_at=excluded.updated_at,
                        active=excluded.active
                    """,
                    (
                        mid,
                        str(item.get("project", "global")).strip().lower() or "global",
                        kind,
                        str(item.get("title", "")).strip(),
                        str(item.get("body", "")).strip(),
                        tags_json,
                        str(item.get("ref_sha", "") or ""),
                        str(item.get("ref_path", "") or ""),
                        created_at,
                        updated_at,
                        active,
                    ),
                )
                restored += 1
            con.execute("INSERT INTO memories_fts(memories_fts) VALUES('rebuild')")
            con.execute("COMMIT")
        except Exception:
            try:
                con.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise
        chk = con.execute("PRAGMA integrity_check").fetchone()[0]
        if chk != "ok":
            raise RuntimeError(f"Post-restore integrity check failed: {chk}")
        return {"status": "restored_json", "mode": mode, "restored": restored, "db_path": str(db_path), "integrity": "ok"}

    src_con = sqlite3.connect(f"file:{src}?mode=ro", uri=True, timeout=15.0)
    try:
        chk_src = src_con.execute("PRAGMA integrity_check").fetchone()[0]
        if chk_src != "ok":
            raise ValueError(f"Backup database failed integrity_check: {chk_src}")
        has_tbl = src_con.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='memories'").fetchone()
        if has_tbl is None:
            raise ValueError("Backup database does not contain memories table")
        src_con.backup(con)
    finally:
        src_con.close()
    con.execute("INSERT INTO memories_fts(memories_fts) VALUES('rebuild')")
    chk = con.execute("PRAGMA integrity_check").fetchone()[0]
    if chk != "ok":
        raise RuntimeError(f"Post-restore integrity check failed: {chk}")
    total = con.execute("SELECT COUNT(*) FROM memories WHERE active = 1").fetchone()[0]
    return {"status": "restored_sqlite", "active_count": total, "source_path": str(src), "db_path": str(db_path), "integrity": "ok"}


def tool_stats(con: sqlite3.Connection, cfg: dict[str, Any], db_path: Path) -> dict[str, Any]:
    total = con.execute("SELECT COUNT(*) FROM memories WHERE active = 1").fetchone()[0]
    by_proj = {
        r["project"]: r["cnt"]
        for r in con.execute("SELECT project, COUNT(*) AS cnt FROM memories WHERE active = 1 GROUP BY project ORDER BY cnt DESC")
    }
    by_kind = {
        r["kind"]: r["cnt"]
        for r in con.execute("SELECT kind, COUNT(*) AS cnt FROM memories WHERE active = 1 GROUP BY kind ORDER BY cnt DESC")
    }
    return {
        "total_active": total,
        "by_project": by_proj,
        "by_kind": by_kind,
        "db_path": str(db_path),
        "db_bytes": db_path.stat().st_size if db_path.is_file() else 0,
        "allow_external_llm": bool(cfg.get("consolidation", {}).get("allow_external_llm", False)),
        "consolidation": cfg.get("consolidation", {}),
    }


TOOLS_SCHEMA = [
    {
        "name": "rig_remember",
        "description": "Zero-LLM note storage with deterministic ID (project+kind+title). Supports explicit collision modes: upsert (default, replaces same title), create (fails on collision unless allow_duplicate=true), or update (fails if missing).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string", "description": "Project key: global or <project-slug> (e.g. billing-api, web-app)"},
                "kind": {"type": "string", "enum": list(VALID_KINDS)},
                "title": {"type": "string"},
                "body": {"type": "string"},
                "mode": {"type": "string", "enum": ["upsert", "create", "update"], "default": "upsert"},
                "allow_duplicate": {"type": "boolean", "default": False},
                "tags": {"type": "array", "items": {"type": "string"}},
                "ref_sha": {"type": "string"},
                "ref_path": {"type": "string"},
            },
            "required": ["project", "kind", "title", "body"],
        },
    },
    {
        "name": "rig_recall",
        "description": "Zero-LLM <5ms FTS5 BM25 recall (with exact LIKE fallback) across durable rig memories.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string"},
                "project": {"type": "string"},
                "kind": {"type": "string"},
                "limit": {"type": "integer", "default": 10},
            },
            "required": ["query"],
        },
    },
    {
        "name": "rig_list",
        "description": "List latest active rig memories filtered optionally by project and kind.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "kind": {"type": "string"},
                "limit": {"type": "integer", "default": 20},
            },
        },
    },
    {
        "name": "rig_ship_record",
        "description": "Record a verified commit/deploy ship receipt with SHA, target, and live URL.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "commit_sha": {"type": "string"},
                "target": {"type": "string"},
                "live_url": {"type": "string"},
                "notes": {"type": "string"},
            },
            "required": ["project", "commit_sha", "target"],
        },
    },
    {
        "name": "rig_ambush_log",
        "description": "Log a resolved read-only test ambush so future briefs pre-authorize it cleanly.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "test_file": {"type": "string"},
                "symbol": {"type": "string"},
                "cause": {"type": "string"},
                "resolution": {"type": "string"},
            },
            "required": ["project", "test_file", "cause", "resolution"],
        },
    },
    {
        "name": "rig_consolidate",
        "description": "Compact project memories into a summary digest (local-only by default: local Ollama fallback or deterministic zero-LLM summary; external cloud APIs require explicit allow_external_llm opt-in).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "limit": {"type": "integer", "default": 30},
                "allow_external_llm": {
                    "type": "boolean",
                    "default": False,
                    "description": "Explicit opt-in to send memories to external LLM APIs (default false: local Ollama or offline deterministic summary only).",
                },
            },
            "required": ["project"],
        },
    },
    {
        "name": "rig_stats",
        "description": "Return counts, DB size, and consolidation model configuration for effturbocache-mem.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "rig_backup",
        "description": "Create an atomic, integrity-verified online SQLite backup copy of rig.sqlite3.",
        "inputSchema": {
            "type": "object",
            "properties": {"dest_path": {"type": "string"}},
            "required": ["dest_path"],
        },
    },
    {
        "name": "rig_export",
        "description": "Export memories to a versioned portable JSON snapshot (effturbocache-mem-export/1) with SHA-256 verification.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "dest_path": {"type": "string"},
                "include_inactive": {"type": "boolean", "default": False},
            },
            "required": ["dest_path"],
        },
    },
    {
        "name": "rig_restore",
        "description": "Restore rig memories from a verified SQLite backup or effturbocache-mem-export/1 JSON file and rebuild FTS5.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "source_path": {"type": "string"},
                "mode": {"type": "string", "enum": ["merge", "replace"], "default": "merge"},
            },
            "required": ["source_path"],
        },
    },
]


def handle_request(con: sqlite3.Connection, cfg: dict[str, Any], db_path: Path, msg: dict[str, Any]) -> dict[str, Any] | None:
    mid = msg.get("id")
    method = msg.get("method", "")
    params = msg.get("params") or {}

    if method == "notifications/initialized":
        return None
    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "effturbocache-mem", "version": "1.0.0"},
            },
        }
    if method == "ping":
        return {"jsonrpc": "2.0", "id": mid, "result": {}}
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS_SCHEMA}}
    if method == "tools/call":
        tname = params.get("name", "")
        targs = params.get("arguments") or {}
        try:
            if tname == "rig_remember":
                res = tool_remember(con, targs)
            elif tname == "rig_recall":
                res = tool_recall(con, targs)
            elif tname == "rig_list":
                res = tool_list(con, targs)
            elif tname == "rig_ship_record":
                res = tool_ship_record(con, targs)
            elif tname == "rig_ambush_log":
                res = tool_ambush_log(con, targs)
            elif tname == "rig_consolidate":
                res = tool_consolidate(con, cfg, targs)
            elif tname == "rig_stats":
                res = tool_stats(con, cfg, db_path)
            elif tname == "rig_backup":
                res = tool_backup(con, db_path, targs)
            elif tname == "rig_export":
                res = tool_export(con, targs)
            elif tname == "rig_restore":
                res = tool_restore(con, db_path, targs)
            else:
                return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Unknown tool: {tname}"}}
            return {
                "jsonrpc": "2.0",
                "id": mid,
                "result": {"content": [{"type": "text", "text": json.dumps(res, ensure_ascii=False, indent=2)}]},
            }
        except Exception as exc:
            return {
                "jsonrpc": "2.0",
                "id": mid,
                "result": {"isError": True, "content": [{"type": "text", "text": f"ERROR: {exc}"}]},
            }
    if mid is not None:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"Method not found: {method}"}}
    return None


def main() -> None:
    cfg = load_config()
    db_path = Path(cfg["db_path"])
    con = open_db(db_path)
    try:
        for line in sys.stdin:
            raw = line.strip().lstrip("\ufeff")
            if not raw:
                continue
            try:
                msg = json.loads(raw)
            except json.JSONDecodeError as exc:
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}}) + "\n")
                sys.stdout.flush()
                continue
            resp = handle_request(con, cfg, db_path, msg)
            if resp is not None:
                sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
                sys.stdout.flush()
    finally:
        con.close()


if __name__ == "__main__":
    main()
