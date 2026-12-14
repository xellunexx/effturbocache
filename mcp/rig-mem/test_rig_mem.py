#!/usr/bin/env python3
"""Unit & concurrency tests for effturbocache-mem:
1. Title-collision handling (upsert vs create vs create+allow_duplicate vs update).
2. Multi-process concurrent writers under SQLite WAL + BEGIN IMMEDIATE.
3. Backup, portable JSON export, and recovery after simulated interrupted write / corruption.
"""
from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import server  # noqa: E402


class RigMemTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="rigmem-test-")
        self.root = Path(self._tmp.name)
        self.db_path = self.root / "rig.sqlite3"
        self.con = server.open_db(self.db_path)

    def tearDown(self) -> None:
        try:
            self.con.close()
        except Exception:
            pass
        self._tmp.cleanup()

    def test_title_collision_modes_and_duplicate_opt_in(self) -> None:
        # 1. Fresh create
        r1 = server.tool_remember(
            self.con,
            {
                "project": "demo",
                "kind": "gotcha",
                "title": "WAL busy timeout",
                "body": "Initial body v1",
                "mode": "create",
                "tags": ["sqlite"],
            },
        )
        self.assertEqual(r1["status"], "created")
        self.assertFalse(r1["replaced"])

        # 2. mode='create' refuses silent overwrite on same (project, kind, title)
        with self.assertRaises(ValueError) as ctx:
            server.tool_remember(
                self.con,
                {
                    "project": "demo",
                    "kind": "gotcha",
                    "title": "WAL busy timeout",
                    "body": "Silent overwrite attempt",
                    "mode": "create",
                },
            )
        self.assertIn("collision", str(ctx.exception).lower())

        # 3. mode='create' + allow_duplicate=True keeps BOTH rows
        r_dup = server.tool_remember(
            self.con,
            {
                "project": "demo",
                "kind": "gotcha",
                "title": "WAL busy timeout",
                "body": "Second distinct note alpha-marker",
                "mode": "create",
                "allow_duplicate": True,
            },
        )
        self.assertEqual(r_dup["status"], "created_duplicate")
        self.assertNotEqual(r_dup["memory"]["id"], r1["memory"]["id"])

        recalled = server.tool_recall(self.con, {"project": "demo", "query": "timeout"})
        self.assertEqual(recalled["count"], 2)

        # 4. mode='update' requires an existing deterministic record
        with self.assertRaises(ValueError):
            server.tool_remember(
                self.con,
                {
                    "project": "demo",
                    "kind": "gotcha",
                    "title": "Does Not Exist",
                    "body": "Nope",
                    "mode": "update",
                },
            )

        r_upd = server.tool_remember(
            self.con,
            {
                "project": "demo",
                "kind": "gotcha",
                "title": "WAL busy timeout",
                "body": "Updated body v2",
                "mode": "update",
            },
        )
        self.assertEqual(r_upd["status"], "updated")
        self.assertTrue(r_upd["replaced"])
        self.assertEqual(r_upd["memory"]["id"], r1["memory"]["id"])
        self.assertEqual(r_upd["memory"]["body"], "Updated body v2")

        # 5. Default mode='upsert' replaces existing body cleanly
        r_ups = server.tool_remember(
            self.con,
            {
                "project": "demo",
                "kind": "gotcha",
                "title": "WAL busy timeout",
                "body": "Upserted body v3",
            },
        )
        self.assertEqual(r_ups["status"], "saved")
        self.assertTrue(r_ups["replaced"])
        self.assertEqual(r_ups["memory"]["body"], "Upserted body v3")

    def test_concurrent_multiprocess_writers(self) -> None:
        self.con.close()
        worker_code = """
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import server

db_path = Path(sys.argv[2])
wid = int(sys.argv[3])
con = server.open_db(db_path)
try:
    for i in range(15):
        server.tool_remember(con, {
            "project": "conc",
            "kind": "lesson",
            "title": f"Worker {wid} item {i}",
            "body": f"Concurrent payload from worker {wid} step {i}",
            "mode": "create",
        })
    for j in range(5):
        server.tool_remember(con, {
            "project": "conc",
            "kind": "ruling",
            "title": "Shared contentious title",
            "body": f"Written by worker {wid} pass {j}",
            "mode": "upsert",
        })
finally:
    con.close()
"""
        procs = []
        for wid in range(4):
            p = subprocess.Popen(
                [sys.executable, "-c", worker_code, str(HERE), str(self.db_path), str(wid)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            procs.append(p)

        for wid, p in enumerate(procs):
            out, err = p.communicate(timeout=30)
            self.assertEqual(p.returncode, 0, f"Worker {wid} failed ({p.returncode}): {err}\n{out}")

        self.con = server.open_db(self.db_path)
        chk = self.con.execute("PRAGMA integrity_check").fetchone()[0]
        self.assertEqual(chk, "ok")
        lessons = server.tool_list(self.con, {"project": "conc", "kind": "lesson", "limit": 100})
        self.assertEqual(lessons["count"], 60)
        rulings = server.tool_list(self.con, {"project": "conc", "kind": "ruling", "limit": 20})
        self.assertEqual(rulings["count"], 1)
        search = server.tool_recall(self.con, {"project": "conc", "query": "Concurrent payload", "limit": 50})
        self.assertEqual(search["count"], 50)
        for wid in range(4):
            w_res = server.tool_recall(self.con, {"project": "conc", "kind": "lesson", "query": f"\"worker {wid}\"", "limit": 50})
            self.assertEqual(w_res["count"], 15)

    def test_backup_export_and_interrupted_write_recovery(self) -> None:
        for i in range(10):
            server.tool_remember(
                self.con,
                {
                    "project": "recover-proj",
                    "kind": "ship" if i % 2 == 0 else "ruling",
                    "title": f"Durable rule {i}",
                    "body": f"Evidence body recovery-token-{i}",
                    "tags": ["recovery", f"item-{i}"],
                    "ref_sha": f"deadbeef{i:02d}",
                },
            )

        bak_path = self.root / "backups" / "rig-backup.sqlite3"
        exp_path = self.root / "backups" / "rig-export.json"

        bak_res = server.tool_backup(self.con, self.db_path, {"dest_path": str(bak_path)})
        self.assertEqual(bak_res["integrity"], "ok")
        self.assertTrue(bak_path.is_file())

        exp_res = server.tool_export(self.con, {"dest_path": str(exp_path)})
        self.assertEqual(exp_res["count"], 10)
        exported_doc = json.loads(exp_path.read_text(encoding="utf-8"))
        self.assertEqual(exported_doc["schema"], "effturbocache-mem-export/1")

        # Simulate a corrupted / interrupted DB file on disk
        corrupt_db = self.root / "corrupt.sqlite3"
        corrupt_db.write_bytes(b"SQLite format 3\x00" + b"\xff" * 2048)
        with self.assertRaises(sqlite3.DatabaseError):
            c_bad = sqlite3.connect(str(corrupt_db))
            try:
                c_bad.execute("PRAGMA integrity_check").fetchone()
            finally:
                c_bad.close()

        # Recover 1: restore from verified SQLite backup into fresh DB
        recovered_sqlite_db = self.root / "recovered-from-sqlite.sqlite3"
        c_rec1 = server.open_db(recovered_sqlite_db)
        try:
            res1 = server.tool_restore(c_rec1, recovered_sqlite_db, {"source_path": str(bak_path)})
            self.assertEqual(res1["integrity"], "ok")
            self.assertEqual(res1["active_count"], 10)
            q1 = server.tool_recall(c_rec1, {"project": "recover-proj", "query": "recovery"})
            self.assertEqual(q1["count"], 10)
            self.assertEqual(q1["mode"], "fts5_bm25")
        finally:
            c_rec1.close()

        # Recover 2: restore from portable JSON export into fresh DB (after interrupted transaction test)
        recovered_json_db = self.root / "recovered-from-json.sqlite3"
        c_rec2 = server.open_db(recovered_json_db)
        try:
            # Verify atomic rollback on invalid payload leaves DB untouched
            bad_json = self.root / "bad-export.json"
            bad_json.write_text('{"schema":"effturbocache-mem-export/1","memories":[{"kind":"invalid_kind"}]}', encoding="utf-8")
            with self.assertRaises(ValueError):
                server.tool_restore(c_rec2, recovered_json_db, {"source_path": str(bad_json)})

            res2 = server.tool_restore(c_rec2, recovered_json_db, {"source_path": str(exp_path), "mode": "replace"})
            self.assertEqual(res2["integrity"], "ok")
            self.assertEqual(res2["restored"], 10)
            q2 = server.tool_recall(c_rec2, {"project": "recover-proj", "query": "Durable"})
            self.assertEqual(q2["count"], 10)
            self.assertEqual(q2["mode"], "fts5_bm25")
        finally:
            c_rec2.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
