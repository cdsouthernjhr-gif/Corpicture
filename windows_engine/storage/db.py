"""SQLite storage. One connection, shared behind a lock."""
import json
import shutil
import sqlite3
import threading

from ai_engine.core.clock import now
from ai_engine.core.paths import DATABASE

VERSIONS = [p.read_text(encoding="utf-8") for p in sorted(DATABASE.glob("*.sql"))]  # shared with the Android app


KEEP_BACKUPS = 5


def open_database(folder):
    """Opens the project database and makes one backup a day. A damaged database is set aside, never deleted,
    and the newest backup takes its place. Returns the database and a message for the user, or None."""
    path, backups, message = folder / "restoreai.db", folder / "backups", None
    backups.mkdir(exist_ok=True)
    try:
        db = Database(path)
        if db.one("PRAGMA quick_check")["quick_check"] != "ok":
            db.close()
            raise sqlite3.DatabaseError("damaged")
    except sqlite3.DatabaseError as e:
        if isinstance(e, sqlite3.OperationalError):
            raise  # locked, or no permission: the file itself is not damaged
        stamp = now().replace(":", "")
        for end in ("", "-wal", "-shm"):
            old = folder / f"restoreai.db{end}"
            if old.exists():
                old.rename(folder / f"restoreai-damaged-{stamp}.db{end}")
        saved = sorted(backups.glob("restoreai-*.db"))
        if saved:
            shutil.copyfile(saved[-1], path)
        db = Database(path)
        message = ("The project list was damaged. " + (f"The backup of {saved[-1].stem[10:]} was restored." if saved
                   else "There was no backup, so a new list was made.") + " Your photos and videos are not affected.")
    today = backups / f"restoreai-{now()[:10]}.db"
    if not today.exists():
        db.backup(today)
        for old in sorted(backups.glob("restoreai-*.db"))[:-KEEP_BACKUPS]:
            old.unlink()
    return db, message


class Database:
    def __init__(self, path):
        self._lock = threading.RLock()
        self._con = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        try:
            self._con.row_factory = sqlite3.Row
            self._con.execute("PRAGMA journal_mode=WAL")
            self._con.execute("PRAGMA foreign_keys=ON")
            version = self._con.execute("PRAGMA user_version").fetchone()[0]
            if version > len(VERSIONS):
                raise RuntimeError(f"{path} was made by a newer version of RestoreAI Studio")
            for n, script in enumerate(VERSIONS[version:], version + 1):
                self._con.executescript(f"BEGIN;{script};PRAGMA user_version={n};COMMIT;")
        except BaseException:
            self._con.close()  # Windows cannot move a file that is still open
            raise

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

    def backup(self, path):
        with self._lock:
            copy = sqlite3.connect(path)
            try:
                self._con.backup(copy)
            finally:
                copy.close()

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
