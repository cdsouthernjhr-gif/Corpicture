"""The part of the local API with which the app connects to a cloud and sends work there."""
import json
import platform
import secrets
import threading
from pathlib import Path

from pydantic import BaseModel, Field

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError

from ..providers import PROVIDERS
from .jobs import CloudJobs
from .provider import Offline
from .vault import Vault

GONE = JobError("Connect to a cloud first.", "NOT_PAIRED")


class ConnectIn(BaseModel):
    provider: str = Field(max_length=40)
    form: dict[str, str] = Field(max_length=8)


class WhereIn(BaseModel):
    where: str = Field(pattern="^(auto|here|cloud)$")


class WorkIn(BaseModel):
    media_id: int
    type: str = Field(max_length=40)
    params: dict = {}


class CloudJobIn(WorkIn):
    consent: bool = False  # the user agreed to send this file, for this job only
    folder: str = ""


class Cloud:
    """The connection of this PC to one cloud. Without one, nothing here does anything."""

    def __init__(self, db, queue, data, publish):
        (data / "cloud").mkdir(exist_ok=True)
        self.db, self.vault, self.publish = db, Vault(data / "cloud" / "access"), publish
        self.saved, self.account, self.error, self.lock = self.vault.load(), None, None, threading.Lock()
        self.jobs = CloudJobs(db, queue, data, self.link, lambda: self.saved["provider"], self.changed)

    def changed(self):
        self.publish({"type": "cloud"})

    def link(self):
        saved = self.saved
        return PROVIDERS[saved["provider"]](saved["access"]) if saved and saved["provider"] in PROVIDERS else None

    def ask(self, action):
        """One request for the user, who waits for it."""
        link = self.link()
        if not link:
            raise GONE
        try:
            return action(link)
        except Offline:
            raise JobError("The cloud server does not answer.", "CLOUD_UNREACHABLE")
        finally:
            link.close()

    def check(self):
        try:
            self.account, self.error = self.ask(lambda p: p.account()), None
        except JobError as e:
            self.error = str(e)
        return self.status()

    def status(self):
        s = self.saved
        used = self.db.one("SELECT COUNT(*) AS jobs, COALESCE(SUM(seconds),0) AS seconds, SUM(cost) AS cost FROM cloud_jobs WHERE consent_at LIKE ?",
                           now()[:7] + "%")
        return {"providers": [{"id": p.id, "title": p.title, "about": p.about} for p in PROVIDERS.values()],
                "connection": s and {"provider": s["provider"], "title": PROVIDERS[s["provider"]].title, "name": s["access"]["name"],
                                     "host": s["access"]["host"], "since": s["since"]},
                "where": self.db.setting("cloud_where", "auto"), "account": self.account if s else None, "error": self.error if s else None,
                "this_pc": used}

    def connect(self, body):
        if body.provider not in PROVIDERS:
            raise JobError("The app does not know this provider.", "INVALID_INPUT")
        with self.lock:
            if self.saved:
                raise JobError("Disconnect the other cloud first.", "BUSY")
            device = self.db.setting("cloud_device") or secrets.token_hex(16)
            self.db.set_setting("cloud_device", device)
            try:
                access = PROVIDERS[body.provider].connect(device, (platform.node() or "Windows PC")[:60], body.form)
            except Offline:
                raise JobError("The cloud server does not answer. Check the address, and that its port is open.", "CLOUD_UNREACHABLE")
            except (KeyError, ValueError, TypeError):
                raise JobError("This address does not answer like a RestoreAI server.", "PAIRING_FAILED")
            saved = {"provider": body.provider, "access": access, "since": now()}
            self.vault.save(saved)
            self.saved = saved
        return self.check()

    def disconnect(self):
        """Deletes everything there first. Returns False when the server could not be told."""
        with self.lock:
            told = True
            try:
                self.ask(lambda p: p.leave())
            except JobError as e:
                told = e.code == "NOT_PAIRED"
            self.jobs.disconnected()
            self.vault.clear()
            self.saved = self.account = self.error = None
        self.changed()
        return told


def add_cloud_routes(app, auth, cloud, found, prepare, plan_here):
    """prepare(media, type, params): checked settings, and what a server needs. plan_here: the same question for this PC."""
    db = cloud.db

    @app.get("/cloud", dependencies=auth)
    def status():
        return cloud.status()

    @app.post("/cloud/check", dependencies=auth)
    def check():
        return cloud.check()

    @app.post("/cloud/connection", dependencies=auth)
    def connect(body: ConnectIn):
        return cloud.connect(body)

    @app.delete("/cloud/connection", dependencies=auth)
    def disconnect():
        return {"told": cloud.disconnect(), **cloud.status()}

    @app.put("/cloud/where", dependencies=auth)
    def where(body: WhereIn):
        db.set_setting("cloud_where", body.where)
        return cloud.status()

    @app.delete("/cloud/data", dependencies=auth)
    def delete_data():
        cloud.ask(lambda p: p.delete_all())
        cloud.jobs.disconnected()
        return cloud.check()

    def work(body):
        media = found(db.one("SELECT * FROM media_files WHERE id=?", body.media_id), "file")
        if not Path(media["path"]).is_file():
            raise JobError("The original file was moved or deleted.", "FILE_MISSING")
        return media, *prepare(media, body.type, body.params)

    @app.post("/cloud/plan", dependencies=auth)
    def plan(body: WorkIn):
        """Asks this PC and the cloud what the work would mean. Only facts of the file leave this PC, not the file or its name."""
        media, _, sent = work(body)
        info = json.loads(media["info"] or "{}")
        facts = {"ending": Path(media["path"]).suffix.lower(), "kind": body.type.split("_")[0], "size": Path(media["path"]).stat().st_size,
                 "type": body.type, "params": sent, "width": media["width"], "height": media["height"],
                 "seconds": info.get("seconds"), "frames": info.get("frames")}
        try:
            there = cloud.ask(lambda p: p.plan(facts))
        except JobError as e:
            there = {"problem": str(e), "code": e.code}
        s = cloud.saved
        return {"work": {**facts, "channels": info.get("channels") or 2}, "here": plan_here(facts), "cloud": there,
                "provider": s and {"title": PROVIDERS[s["provider"]].title, "name": s["access"]["name"], "host": s["access"]["host"]},
                "account": cloud.account}

    @app.post("/cloud/jobs", dependencies=auth, status_code=201)
    def add(body: CloudJobIn):
        if not cloud.saved:
            raise GONE
        media, kept, _ = work(body)
        if body.folder:
            kept = {**kept, "export": {**kept.get("export", {}), "folder": body.folder}}
        return cloud.jobs.add(media, body.type, kept, body.consent)
