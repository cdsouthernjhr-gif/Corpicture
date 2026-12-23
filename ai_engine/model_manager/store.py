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


def file_hash(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            digest.update(chunk)
    return digest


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
            try:
                partial = round((self.folder / f"{m['id']}.part").stat().st_size / m["file_size_bytes"], 3)
            except FileNotFoundError:  # also when the download ends at this moment
                partial = None
            out.append({**m, "partial": partial,
                        "verified": d.get("verified"), "installed": self.path(m["id"]) is not None, "progress": d.get("progress"),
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
            job = self._downloads[model_id] = {"progress": 0.0, "cancel": threading.Event(), "error": None, "keep": False}
        threading.Thread(target=self._download, args=(m, job), daemon=True).start()

    def cancel(self, model_id):
        self._stop(model_id, keep=False)
        if self._downloads.get(model_id, {}).get("progress") is None:
            (self.folder / f"{model_id}.part").unlink(missing_ok=True)
        self.notify({"type": "models"})

    def pause(self, model_id):
        """Stops a download but keeps what has arrived; install() continues it."""
        self._stop(model_id, keep=True)

    def _stop(self, model_id, keep):
        if model_id in self._downloads:
            self._downloads[model_id]["keep"] = keep
            self._downloads[model_id]["cancel"].set()

    def verify(self, model_id):
        """Reads the whole file again and compares its checksum. A damaged file is removed."""
        m, p = self.items[model_id], self.path(model_id)
        if not p:
            raise ModelError("This model is not installed.")
        ok = file_hash(p).hexdigest() == (m.get("bundled_sha256") or m["sha256"])
        self._downloads.setdefault(model_id, {})["verified"] = ok
        if not ok and not m.get("bundled_file"):
            p.unlink()
            self._record(m)
        self.notify({"type": "models"})
        if not ok:
            raise ModelError("This model file is damaged. " + ("Extract the app again." if m.get("bundled_file")
                             else "It was removed; download it again."))

    def remove(self, model_id):
        m = self.items[model_id]
        if m.get("bundled_file"):
            raise ModelError("This model is part of the app and cannot be removed.")
        (self.folder / f"{model_id}.onnx").unlink(missing_ok=True)
        self._record(m)
        self.notify({"type": "models"})

    def _download(self, m, job):
        part, keep = self.folder / f"{m['id']}.part", False
        try:
            size = part.stat().st_size if part.exists() else 0
            if size >= m["file_size_bytes"]:
                part.unlink()
                size = 0
            headers = {"User-Agent": "RestoreAI-Studio", **({"Range": f"bytes={size}-"} if size else {})}
            req = urllib.request.Request(m["download_url"], headers=headers)
            with urllib.request.urlopen(req, timeout=60) as res:
                if size and res.status != 206:  # this server always sends the whole file
                    size = 0
                digest, last = file_hash(part) if size else hashlib.sha256(), 0
                with open(part, "ab" if size else "wb") as f:
                    while chunk := res.read(256 * 1024):
                        if job["cancel"].is_set():
                            keep = job["keep"]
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
            if size < m["file_size_bytes"]:
                raise OSError("the connection was closed early")
            if digest.hexdigest() != m["sha256"]:
                raise ModelError("The downloaded file is damaged or was changed. It was deleted; try again.")
            os.replace(part, self.folder / f"{m['id']}.onnx")
            self._record(m)
        except ModelError as e:
            job["error"] = str(e)
        except OSError as e:  # includes network errors
            job["error"] = f"The download stopped: {e}. It can be continued."
            keep = True
        finally:
            if not keep:
                part.unlink(missing_ok=True)
            job["progress"] = None
            self.notify({"type": "models"})
