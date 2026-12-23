"""The part of the local API with which the Windows app controls the Device Bridge."""
import threading
from types import SimpleNamespace
from urllib.parse import urlencode

import segno
from fastapi import HTTPException
from pydantic import BaseModel, Field

from ai_engine.core.errors import JobError

from . import identity
from .pairing import Pairing
from .server import BridgeServer, addresses, create_bridge
from .transfers import Transfers


class BridgeIn(BaseModel):
    enabled: bool | None = None
    keep_files: bool | None = None
    name: str | None = Field(None, min_length=1, max_length=60, pattern=r"^[^\x00-\x1f]*\S[^\x00-\x1f]*$")


class Bridge:
    """Everything of the bridge that lives as long as the app."""

    def __init__(self, db, queue, data, actions, publish, version, host="0.0.0.0", port=None, service=None):
        self.db, self.where = db, {"host": host, **({} if port is None else {"port": port})}
        self.lock = threading.Lock()
        cert, key = identity.certificate(data / "bridge")
        self.fingerprint = identity.fingerprint(cert)
        changed = lambda: publish({"type": "bridge"})
        me = lambda: identity.load(db)
        self.service = service
        self.transfers = Transfers(db, queue, data, actions, lambda: not service and me()["keep_files"], changed, service)
        self.pairing = Pairing(db, me, self.fingerprint, changed)
        self.server = BridgeServer(create_bridge(self.pairing, self.transfers, me, version, service), cert, key,
                                   None if service else lambda: {"id": me()["id"], "name": me()["name"]})
        if service:
            identity.save(db, enabled=True, name=service.config.name)
        self.error = None

    def start(self):
        self.transfers.start()
        if self.service:
            self.service.start(self.transfers)
        if identity.load(self.db)["enabled"]:
            try:
                self.switch(True)
            except (JobError, OSError) as e:
                self.error = str(e)  # shown on the Device Bridge page; the rest of the app works

    def switch(self, on):
        with self.lock:
            self.error = None
            if on and not self.server.port:
                self.server.start(**self.where)
            elif not on and self.server.port:
                self.pairing.close()
                self.server.stop()

    def stop(self):
        if self.service:
            self.service.stop()
        self.switch(False)
        self.transfers.stop()

    def status(self):
        me = identity.load(self.db)
        pairing = self.pairing.state() if self.server.port else None
        if pairing:
            link = "restoreai://pair?" + urlencode({"a": ",".join(addresses()), "p": self.server.port,
                                                    "f": self.fingerprint, "c": pairing["code"]}, safe=",")
            pairing |= {"link": link, "qr": ["".join("1" if dot else "0" for dot in line) for line in segno.make(link, error="m").matrix]}
        return {**me, "running": bool(self.server.port), "port": self.server.port, "addresses": addresses(), "error": self.error,
                "pairing": pairing,
                "devices": self.db.all("SELECT id, name, paired_at, last_seen_at FROM paired_devices ORDER BY name"),
                "jobs": [self._job(r) for r in self.db.all("SELECT id, device_name, name, kind, type, size_bytes, received_bytes, status, "
                                                           "error, job_id, created_at, finished_at FROM bridge_jobs ORDER BY id DESC LIMIT 50")]}

    def _job(self, row):
        job = self.db.one("SELECT status, progress FROM restoration_jobs WHERE id=?", row["job_id"]) if row["status"] == "working" else None
        return {**row, "status": job["status"] if job else row["status"], "progress": job["progress"] if job else None}


def add_bridge_routes(app, auth, bridge):
    @app.get("/bridge", dependencies=auth)
    def status():
        return bridge.status()

    @app.put("/bridge", dependencies=auth)
    def change(body: BridgeIn):
        if body.enabled is not None:
            bridge.switch(body.enabled)
        values = body.model_dump(exclude_none=True)
        if "name" in values:
            values["name"] = values["name"].strip()
        identity.save(bridge.db, **values)
        return bridge.status()

    @app.post("/bridge/pairing", dependencies=auth)
    def open_pairing():
        if not bridge.server.port:
            raise HTTPException(409, "Switch on the Device Bridge first.")
        bridge.pairing.open()
        return bridge.status()

    @app.delete("/bridge/pairing", dependencies=auth)
    def close_pairing():
        bridge.pairing.close()
        return bridge.status()

    @app.delete("/bridge/devices/{device_id}", dependencies=auth)
    def remove_device(device_id: str):
        bridge.pairing.remove(device_id)
        bridge.transfers.forget_device(device_id)
        return bridge.status()

    @app.post("/bridge/jobs/{row_id}/cancel", dependencies=auth)
    def cancel(row_id: int):
        row = bridge.db.one("SELECT * FROM bridge_jobs WHERE id=?", row_id)
        if not row:
            raise HTTPException(404, "This job does not exist.")
        bridge.transfers.close(row, "cancelled", "Cancelled on the PC.")
        return bridge.status()


def actions_from(**functions):
    return SimpleNamespace(**functions)
