"""What a cloud server does beyond the Device Bridge: limits, prices, and deleting what nobody needs any more."""
import logging
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

from pydantic import BaseModel, ConfigDict, Field

from ai_engine.core.clock import now
from ai_engine.core.errors import JobError

log = logging.getLogger("restoreai.cloud")


class Config(BaseModel):
    """cloud.json in the data folder. The owner of the server writes it."""
    model_config = ConfigDict(extra="forbid")

    name: str = Field("My RestoreAI server", min_length=1, max_length=60, pattern=r"^[^\x00-\x1f]+$")
    address: str = Field("", pattern=r"^[A-Za-z0-9.-]{0,253}$")  # how the internet reaches this server, for the QR code
    port: int = Field(47653, ge=1, le=65535)
    keep_hours: int = Field(24, ge=1, le=168)  # results nobody fetched and unfinished uploads are deleted after this
    minutes_per_month: int | None = Field(None, ge=1)  # processing time of all devices together; None: no limit
    price_per_hour: float | None = Field(None, ge=0)  # what the owner pays for the server, only to show an estimate
    currency: str = Field("", max_length=8)
    ram_limit_gb: float = Field(4, ge=1, le=12)


class Service:
    """Used by the Device Bridge code when it runs on a cloud server."""

    def __init__(self, db, queue, config):
        self.db, self.queue, self.config = db, queue, config
        self.running, self.over, self.transfers = {}, threading.Event(), None

    # --- time and cost ---

    def _used(self):
        done = self.db.one("SELECT COALESCE(SUM(seconds),0) AS s, COALESCE(SUM(jobs),0) AS n FROM cloud_usage WHERE month=?", now()[:7])
        return done["s"] + sum(time.monotonic() - began for began in list(self.running.values())), done["n"]

    def left(self):
        """Seconds of processing left this month, or None without a limit."""
        limit = self.config.minutes_per_month
        return None if limit is None else max(0.0, limit * 60 - self._used()[0])

    def cost(self, seconds):
        price = self.config.price_per_hour
        return None if price is None or seconds is None else round(max(1, seconds) / 3600 * price, 6)

    def allow(self, seconds):
        """Refuses new work without time left. seconds: the estimate, if there is one."""
        left = self.left()
        if left is not None and (left <= 0 or (seconds or 0) > left):
            raise JobError(f"The limit of {self.config.minutes_per_month} minutes for this month leaves {left / 60:.0f} minutes. "
                           "This work needs more.", "QUOTA_EXCEEDED")

    def account(self):
        used, jobs = self._used()
        c = self.config
        return {"used_seconds": round(used), "left_seconds": self.left(), "minutes_per_month": c.minutes_per_month, "jobs": jobs,
                "price_per_hour": c.price_per_hour, "currency": c.currency, "keep_hours": c.keep_hours}

    def on_event(self, event):
        """Notes how long each job ran, also when it failed: the server costs the same."""
        job = event.get("job")
        if not job:
            return
        began = self.running.get(job["id"])
        if job["status"] == "running":
            self.running.setdefault(job["id"], time.monotonic())
        elif began is not None:
            del self.running[job["id"]]
            owner = self.db.one("SELECT device_id FROM bridge_jobs WHERE media_id=? ORDER BY id DESC", job["media_id"])
            self.db.execute("INSERT INTO cloud_usage (device_id, month, jobs, seconds) VALUES (?,?,1,?) ON CONFLICT(device_id, month) "
                            "DO UPDATE SET jobs=jobs+1, seconds=seconds+excluded.seconds", owner["device_id"] if owner else "",
                            now()[:7], time.monotonic() - began)
        if job["status"] != "queued":  # the time until deletion counts from the last change
            self.db.execute("UPDATE bridge_jobs SET changed_at=? WHERE media_id=? AND finished_at IS NULL", now(), job["media_id"])

    # --- deleting ---

    def start(self, transfers):
        self.transfers = transfers
        for job in self.db.all("SELECT id FROM restoration_jobs WHERE status='interrupted' AND note IS NOT 'Paused.'"):
            self.queue.resume(job["id"])  # the server was restarted; nobody sits in front of it to continue the work
        threading.Thread(target=self._clean, daemon=True).start()

    def stop(self):
        self.over.set()

    def _clean(self):
        while True:
            try:
                self.purge()
            except Exception:
                log.exception("cleaning")
            if self.over.wait(600):
                return

    def purge(self):
        """Deletes what is older than keep_hours: first the files of open work, later also the note that it existed."""
        old = (datetime.now(timezone.utc) - timedelta(hours=self.config.keep_hours)).isoformat(timespec="seconds")
        for row in self.db.all("SELECT * FROM bridge_jobs WHERE finished_at IS NULL AND changed_at<?", old):
            if row["media_id"] is None or not self.db.one("SELECT 1 FROM restoration_jobs WHERE media_id=? AND status IN ('queued','running')",
                                                          row["media_id"]):
                self.transfers.close(row, "cancelled", f"Deleted, because nobody fetched it within {self.config.keep_hours} hours.")
        self.db.execute("DELETE FROM bridge_jobs WHERE finished_at<?", old)

    def forget(self, device_id):
        """Deletes the files, jobs and notes of one device. Only the time it used stays."""
        self.transfers.forget_device(device_id)
        self.db.execute("DELETE FROM bridge_jobs WHERE device_id=?", device_id)


def load(data):
    file = Path(data) / "cloud.json"
    return Config.model_validate_json(file.read_text(encoding="utf-8")) if file.is_file() else Config()
