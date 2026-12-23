"""SQLite storage. One connection, shared behind a lock."""
import json
import sqlite3
import threading

from ai_engine.core.clock import now
from ai_engine.core.paths import DATABASE

VERSIONS = [p.read_text(encoding="utf-8") for p in sorted(DATABASE.glob("*.sql"))]  # shared with the Android app


class Database:
    def __init__(self, path):
        self._lock = threading.RLock()
        self._con = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self._con.row_factory = sqlite3.Row
        self._con.execute("PRAGMA journal_mode=WAL")
        self._con.execute("PRAGMA foreign_keys=ON")
        version = self._con.execute("PRAGMA user_version").fetchone()[0]
        if version > len(VERSIONS):
            raise RuntimeError(f"{path} was made by a newer version of RestoreAI Studio")
        for n, script in enumerate(VERSIONS[version:], version + 1):
            self._con.executescript(f"BEGIN;{script};PRAGMA user_version={n};COMMIT;")

    def execute(self, sql, *args):
        """Runs one statement; returns the new row id for an INSERT."""
        with self._lock:
            return self._con.execute(sql, args).lastrowid

    def all(self, sql, *args):
        with self._lock:
            return [dict(r) for r in self._con.execute(sql, args)]

    def one(self, sql, *args):
        rows = self.all(sql, *args)
        return rows[0] if rows else None

    def transaction(self):
        return _Transaction(self._con, self._lock)

    def setting(self, key, default=None):
        row = self.one("SELECT value FROM application_settings WHERE key=?", key)
        return json.loads(row["value"]) if row else default

    def set_setting(self, key, value):
        self.execute("INSERT INTO application_settings VALUES (?,?) "
                     "ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, json.dumps(value))

    def log(self, event, job_id=None, project_id=None, detail=None):
        self.execute("INSERT INTO processing_history (job_id, project_id, event, detail, at) VALUES (?,?,?,?,?)",
                     job_id, project_id, event, detail, now())

    def close(self):
        with self._lock:
            self._con.close()


class _Transaction:
    def __init__(self, con, lock):
        self.con, self.lock = con, lock

    def __enter__(self):
        self.lock.acquire()
        self.con.execute("BEGIN")

    def __exit__(self, kind, *_):
        try:
            self.con.execute("ROLLBACK" if kind else "COMMIT")
        finally:
            self.lock.release()
