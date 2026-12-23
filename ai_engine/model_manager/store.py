"""The model list, and installing models after the user agrees to the download."""
import hashlib
import json
import os
import shutil
import threading
import time
import urllib.request

from ..core.clock import now
from ..core.paths import MODELS, ROOT


class ModelError(Exception):
    pass


def manifest():
    return json.loads((MODELS / "manifest.json").read_text(encoding="utf-8"))["models"]


class ModelStore:
    def __init__(self, db, data, notify):
        self.db, self.folder, self.notify = db, data / "models", notify
        self.folder.mkdir(exist_ok=True)
        self.items = {m["id"]: m for m in manifest()}
        self._lock = threading.Lock()
        self._downloads = {}  # id -> {"progress", "cancel", "error"}
        for m in self.items.values():
            self._record(m)

    def path(self, model_id):
        """The model file, or None if it is not installed. A full checksum is made when a file is
        installed; checking the size afterwards keeps the start fast on a hard disk."""
        m = self.items[model_id]
        if m.get("bundled_file"):
            p = ROOT / m["bundled_file"]
            return p if p.exists() else None
        p = self.folder / f"{model_id}.onnx"
        return p if p.exists() and p.stat().st_size == m["file_size_bytes"] else None

    def _record(self, m):
        p = self.path(m["id"])
        self.db.execute("INSERT INTO ai_models VALUES (?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET version=excluded.version, "
                        "installed=excluded.installed, path=excluded.path, checked_at=excluded.checked_at",
                        m["id"], m["version"], bool(p), str(p) if p else None, now())

    def listing(self):
        out = []
        for m in self.items.values():
            d = self._downloads.get(m["id"], {})
            out.append({**m, "installed": self.path(m["id"]) is not None, "progress": d.get("progress"),
                        "install_error": d.get("error"), "can_install": bool(m.get("download_url"))})
        return out

    def install(self, model_id):
        m = self.items[model_id]
        if not m.get("download_url"):
            raise ModelError("This model cannot be installed yet.")
        if self.path(model_id):
            raise ModelError("This model is already installed.")
        with self._lock:
            if self._downloads.get(model_id, {}).get("progress") is not None:
                raise ModelError("This model is already being downloaded.")
            if shutil.disk_usage(self.folder).free < m["file_size_bytes"] + 1024**3:
                raise ModelError("Not enough free disk space for this model.")
            job = self._downloads[model_id] = {"progress": 0.0, "cancel": threading.Event(), "error": None}
        threading.Thread(target=self._download, args=(m, job), daemon=True).start()

    def cancel(self, model_id):
        if model_id in self._downloads:
            self._downloads[model_id]["cancel"].set()

    def remove(self, model_id):
        m = self.items[model_id]
        if m.get("bundled_file"):
            raise ModelError("This model is part of the app and cannot be removed.")
        (self.folder / f"{model_id}.onnx").unlink(missing_ok=True)
        self._record(m)
        self.notify({"type": "models"})

    def _download(self, m, job):
        part = self.folder / f"{m['id']}.part"
        try:
            digest, size, last = hashlib.sha256(), 0, 0
            req = urllib.request.Request(m["download_url"], headers={"User-Agent": "RestoreAI-Studio"})
            with urllib.request.urlopen(req, timeout=60) as res, open(part, "wb") as f:
                while chunk := res.read(256 * 1024):
                    if job["cancel"].is_set():
                        return
                    size += len(chunk)
                    if size > m["file_size_bytes"]:
                        raise ModelError("The file on the server is not the expected one.")
                    f.write(chunk)
                    digest.update(chunk)
                    job["progress"] = size / m["file_size_bytes"]
                    if time.monotonic() - last > 0.5:
                        last = time.monotonic()
                        self.notify({"type": "models"})
            if digest.hexdigest() != m["sha256"]:
                raise ModelError("The downloaded file is damaged or was changed. It was deleted; try again.")
            os.replace(part, self.folder / f"{m['id']}.onnx")
            self._record(m)
        except ModelError as e:
            job["error"] = str(e)
        except OSError as e:  # includes network errors
            job["error"] = f"The download failed: {e}"
        finally:
            part.unlink(missing_ok=True)
            job["progress"] = None
            self.notify({"type": "models"})
