"""The model list. Files are checked against their SHA-256 before they count as installed."""
import hashlib
import json

from .db import now
from .paths import MODELS, ROOT


def refresh(db):
    """Check bundled files once at start; later calls read the result from the database."""
    for m in json.loads((MODELS / "manifest.json").read_text(encoding="utf-8"))["models"]:
        path = ROOT / m["bundled_file"] if m.get("bundled_file") else None
        ok = bool(path and path.exists()
                  and hashlib.sha256(path.read_bytes()).hexdigest() == m["bundled_sha256"])
        db.execute("INSERT INTO ai_models VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET version=excluded.version, "
                   "installed=excluded.installed, path=excluded.path, checked_at=excluded.checked_at",
                   m["id"], m["version"], ok, str(path) if ok else None, now())


def listing(db):
    state = {r["id"]: r for r in db.all("SELECT * FROM ai_models")}
    manifest = json.loads((MODELS / "manifest.json").read_text(encoding="utf-8"))["models"]
    return [{**m, "installed": bool(state.get(m["id"], {}).get("installed"))} for m in manifest]
