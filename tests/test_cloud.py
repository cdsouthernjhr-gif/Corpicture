"""The cloud: a real job service on its own port, and the app that sends work there. The server is the same code a rented
computer runs; only the distance is missing here."""
import json
import os
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from ai_engine.core.paths import ROOT
from cloud.adapter.jobs import WAITING
from cloud.adapter.vault import Vault
from cloud.job_service.service import Config
from tests.test_audio import melody, write
from tests.test_backend import TOKEN
from tests.test_backend import photo as draw
from tests.test_backend import wait as wait_for
from tests.test_bridge import Phone
from tests.test_video import make, picture
from windows_engine.api.app import create_app
from windows_engine.device_bridge import server as bridge_server


def photo(folder, name="grandma.png"):
    return draw(folder / name)


def wait(c, jid, seconds=60):
    return wait_for(c, jid, "done", "failed", "cancelled", seconds=seconds)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Server:
    """The job service; it can be switched off and on again like a real one."""

    def __init__(self, folder, **config):
        self.folder, self.config = folder, Config(name="Test server", port=free_port(), **config)
        folder.mkdir()
        self.client = None

    def on(self):
        self.app = create_app(self.folder, "x" * 40, scan_on_start=False, bridge_at={"host": "127.0.0.1", "port": self.config.port}, cloud=self.config)
        self.client = TestClient(self.app)
        self.client.__enter__()
        assert self.app.state.bridge.server.port == self.config.port
        return self

    def off(self):
        if self.client:
            self.client.__exit__(None, None, None)
            self.client = None

    @property
    def db(self):
        return self.app.state.db

    def code(self):
        return self.app.state.bridge.pairing.open()["code"]

    def files(self):
        return [p for p in (self.folder / "received").rglob("*") if p.is_file()] + [p for p in (self.folder / "output").rglob("*") if p.is_file()]


@pytest.fixture
def server(tmp_path):
    s = Server(tmp_path / "server", price_per_hour=3.6, currency="USD", minutes_per_month=60).on()
    yield s
    s.off()


@pytest.fixture
def app(tmp_path):
    (tmp_path / "app").mkdir()
    with TestClient(create_app(tmp_path / "app", TOKEN, scan_on_start=False, bridge_at={"host": "127.0.0.1", "port": 0})) as c:
        c.headers["x-restoreai-token"] = TOKEN
        c.app.state.cloud.jobs.patience = 0.3
        yield c


def connect(app, server):
    r = app.post("/cloud/connection", json={"provider": "restoreai_server", "form": {"address": f"127.0.0.1:{server.config.port}", "code": server.code()}})
    assert r.status_code == 200, r.text
    return r.json()


def media(app, path, name="Family", **more):
    pid = app.post("/projects", json={"name": name}).json()["id"]
    r = app.post(f"/projects/{pid}/media", json={"path": str(path), **more})
    assert r.status_code == 201, r.text
    return r.json()


def send(app, m, job_type="photo_edit", params=None, consent=True, **more):
    return app.post("/cloud/jobs", json={"media_id": m["id"], "type": job_type, "params": params or {}, "consent": consent, **more})


def until(check, seconds=60):
    ends = time.monotonic() + seconds
    while not (found := check()):
        assert time.monotonic() < ends, "waited too long"
        time.sleep(0.05)
    return found


def cloud_row(app, job):
    return app.app.state.db.one("SELECT * FROM cloud_jobs WHERE job_id=?", job["id"])


def test_nothing_without_a_connection(app, tmp_path):
    status = app.get("/cloud").json()
    assert status["connection"] is None and status["providers"][0]["id"] == "restoreai_server"
    m = media(app, photo(tmp_path))
    r = send(app, m)
    assert (r.status_code, r.json()["code"]) == (400, "NOT_PAIRED")
    assert app.get("/jobs").json() == []


def test_photo_goes_to_the_cloud_and_nothing_stays_there(app, server, tmp_path):
    status = connect(app, server)
    assert status["connection"]["name"] == "Test server"
    assert status["account"]["price_per_hour"] == 3.6 and status["account"]["keep_hours"] == 24
    assert "token" not in json.dumps(status)
    source = photo(tmp_path)
    before = source.read_bytes()
    m = media(app, source)
    r = send(app, m, params={"rotate": 90})
    assert r.status_code == 201, r.text
    job = wait(app, r.json()["id"])
    assert (job["status"], job["location"], job["provider"]) == ("done", "CLOUD", None), job
    with Image.open(source) as a, Image.open(job["output_path"]) as b:
        assert b.size == (a.height, a.width)
    assert Path(job["output_path"]).is_relative_to(tmp_path / "app") and source.read_bytes() == before
    row = until(lambda: (r := cloud_row(app, job))["deleted_at"] and r)
    assert row["consent_at"] and row["status"] == "done"
    assert row["cost"] == pytest.approx(row["seconds"] * 3.6 / 3600, abs=1e-3)
    assert server.files() == []
    account = app.post("/cloud/check").json()["account"]
    assert account["jobs"] == 1 and account["left_seconds"] < 3600
    assert app.get("/cloud").json()["this_pc"]["jobs"] == 1
    # A second result does not replace the first.
    again = wait(app, send(app, m, params={"rotate": 90}).json()["id"])
    assert again["output_path"] != job["output_path"] and Path(job["output_path"]).is_file()


def test_nothing_is_sent_without_consent(app, server, tmp_path):
    connect(app, server)
    m = media(app, photo(tmp_path))
    r = send(app, m, consent=False)
    assert (r.status_code, r.json()["code"]) == (400, "CONSENT_MISSING")
    assert app.get("/jobs").json() == []
    # A plan sends facts, not the file and not its name.
    plan = app.post("/cloud/plan", json={"media_id": m["id"], "type": "photo_edit", "params": {}}).json()
    assert plan["cloud"]["problem"] is None and plan["here"]["problem"] is None
    assert plan["work"]["width"] == m["width"] and Path(m["path"]).stem not in json.dumps(plan)
    assert server.db.all("SELECT * FROM bridge_jobs") == [] and server.files() == []


def test_failed_work_needs_consent_again(app, server, tmp_path):
    connect(app, server)
    m = media(app, photo(tmp_path))
    r = send(app, m, "photo_repair", {"auto": True})
    job = wait(app, r.json()["id"])
    assert (job["status"], job["error_code"]) == ("failed", "MODEL_MISSING")
    assert "cloud" in job["error"] and "PC" not in job["error"]
    r = app.post(f"/jobs/{job['id']}/resume")
    assert (r.status_code, r.json()["code"]) == (400, "CONSENT_MISSING")


def test_sound_and_video(app, server, tmp_path):
    connect(app, server)
    sound = media(app, write(tmp_path / "talk.wav", melody()))
    video = media(app, make(tmp_path / "clip.mp4", [picture(n) for n in range(20)]), "Film")
    params = {"noise": "gentle", "format": "flac"}
    a = send(app, sound, "audio_restore", params, folder=str(tmp_path)).json()
    b = send(app, video, "video_restore", {"settings": {"denoise": 1}, "export": {"audio": "none"}}).json()
    a, b = wait(app, a["id"]), wait(app, b["id"], 120)
    assert a["status"] == b["status"] == "done", (a, b)
    assert Path(a["output_path"]).parent == tmp_path and a["output_path"].endswith(".flac")
    assert Path(b["output_path"]).stat().st_size > 1000
    # What only this PC knows is not lost silently.
    until(lambda: app.get(f"/media/{video['id']}/video").json()["scenes"])
    app.app.state.db.execute("UPDATE scene_segments SET excluded=1 WHERE media_id=?", video["id"])
    assert send(app, video, "video_restore").json()["code"] == "NOT_SUPPORTED"


def test_work_waits_while_the_server_is_off(app, server, tmp_path):
    connect(app, server)
    m = media(app, photo(tmp_path))
    server.off()
    job = send(app, m).json()
    waiting = until(lambda: (j := app.get("/jobs").json()[0])["note"] == WAITING and j)
    assert waiting["status"] == "queued" and app.post("/cloud/check").json()["error"]
    # The work of this PC does not wait for the cloud.
    here = app.post("/jobs", json={"media_id": m["id"], "type": "photo_edit", "params": {}}).json()
    assert wait(app, here["id"])["status"] == "done"
    server.on()
    assert wait(app, job["id"])["status"] == "done"


def test_a_restart_of_the_app_continues(tmp_path, server):
    (tmp_path / "app").mkdir()
    start = lambda: TestClient(create_app(tmp_path / "app", TOKEN, scan_on_start=False, bridge_at={"host": "127.0.0.1", "port": 0}),
                              headers={"x-restoreai-token": TOKEN})
    with start() as c:
        connect(c, server)
        m = media(c, photo(tmp_path))
        server.off()
        job = send(c, m).json()
        until(lambda: c.get("/jobs").json()[0]["note"] == WAITING)
    server.on()
    with start() as c:
        assert c.get("/cloud").json()["connection"]["name"] == "Test server"
        assert wait(c, job["id"])["status"] == "done"


def test_cancel_deletes_there(app, server, tmp_path, monkeypatch):
    connect(app, server)
    release = threading.Event()
    run = server.app.state.queue._run
    monkeypatch.setattr(server.app.state.queue, "_run", lambda job: (release.wait(30), run(job))[1])
    job = send(app, media(app, photo(tmp_path))).json()
    until(lambda: server.db.one("SELECT 1 FROM restoration_jobs WHERE status='running'"))
    assert server.files()
    assert app.post(f"/jobs/{job['id']}/cancel").json()["status"] == "cancelled"
    release.set()
    until(lambda: cloud_row(app, job)["status"] == "deleted")
    assert server.files() == [] and app.get("/jobs").json()[0]["status"] == "cancelled"
    assert not (tmp_path / "app" / "cloud" / str(job["id"])).exists()


def test_quota(app, tmp_path):
    server = Server(tmp_path / "small", minutes_per_month=1).on()
    try:
        connect(app, server)
        server.db.execute("INSERT INTO cloud_usage VALUES ('someone', strftime('%Y-%m','now'), 3, 61)")
        m = media(app, photo(tmp_path))
        plan = app.post("/cloud/plan", json={"media_id": m["id"], "type": "photo_edit", "params": {}}).json()["cloud"]
        assert plan["code"] == "QUOTA_EXCEEDED"
        job = wait(app, send(app, m).json()["id"])
        assert job["error_code"] == "QUOTA_EXCEEDED" and server.files() == []
    finally:
        server.off()


def test_delete_everything_and_disconnect(app, server, tmp_path):
    connect(app, server)
    # Another device of the same server keeps its work.
    other = Phone(server.config.port, "Other")
    assert other.pair(server.code())[0] == 200
    data, spec = other.job(photo(tmp_path, name="other.png"), "photo", "photo_edit")
    other.upload(data, spec)
    done = wait(app, send(app, media(app, photo(tmp_path))).json()["id"])
    assert app.delete("/cloud/data").status_code == 200
    names = [r["device_name"] for r in server.db.all("SELECT device_name FROM bridge_jobs")]
    assert names == ["Other"] and Path(done["output_path"]).is_file()
    assert other.wait(spec["key"], "done")
    r = app.delete("/cloud/connection").json()
    assert r["told"] is True and r["connection"] is None
    assert [d["name"] for d in server.db.all("SELECT name FROM paired_devices")] == ["Other"]
    assert not (tmp_path / "app" / "cloud" / "access").exists()


def test_the_server_deletes_what_nobody_fetches(server, tmp_path):
    phone = Phone(server.config.port)
    assert phone.pair(server.code())[0] == 200
    data, spec = phone.job(photo(tmp_path), "photo", "photo_edit")
    phone.upload(data, spec)
    phone.wait(spec["key"], "done")
    half, begun = phone.job(photo(tmp_path, name="b.png"), "photo", "photo_edit")
    phone.send("POST", "/v1/jobs", begun)
    phone.send("PUT", f"/v1/jobs/{begun['key']}/data?offset=0", half[:1000])
    service = server.app.state.bridge.service
    service.purge()
    assert len(server.files()) == 3  # still in time
    server.db.execute("UPDATE bridge_jobs SET changed_at='2020-01-01T00:00:00+00:00'")
    service.purge()
    assert server.files() == [] and phone.send("GET", f"/v1/jobs/{spec['key']}")[1]["status"] == "cancelled"
    server.db.execute("UPDATE bridge_jobs SET finished_at='2020-01-01T00:00:00+00:00'")
    service.purge()
    assert server.db.all("SELECT * FROM bridge_jobs") == []


def test_only_the_cloud_answers_the_internet(app, server, monkeypatch):
    monkeypatch.setattr(bridge_server, "local", lambda address: False)
    assert Phone(server.config.port).send("GET", "/v1/pc")[0] == 403  # answered: this device is not connected
    port = app.put("/bridge", json={"enabled": True}).json()["port"]
    phone = Phone(port)
    # A PC at home refuses it before anything is read.
    assert phone.send("POST", "/v1/pair", {"id": phone.id, "name": "x", "nonce": phone.id}) == (403, None)
    code, text = Phone(server.config.port).send("GET", "/projects")
    assert code == 404  # the local API is not there


def test_a_pc_at_home_or_another_server_is_not_a_cloud(app, server, tmp_path):
    port = app.put("/bridge", json={"enabled": True}).json()["port"]
    code = app.post("/bridge/pairing").json()["pairing"]["code"]
    r = app.post("/cloud/connection", json={"provider": "restoreai_server", "form": {"address": f"127.0.0.1:{port}", "code": code}})
    assert r.json()["code"] == "INVALID_INPUT"
    form = {"address": f"127.0.0.1:{server.config.port}", "code": "AAAAAAAA"}
    server.code()
    assert app.post("/cloud/connection", json={"provider": "restoreai_server", "form": form}).json()["code"] == "PAIRING_FAILED"
    assert app.post("/cloud/connection", json={"provider": "restoreai_server", "form": {"address": "http://x/y"}}).json()["code"] == "INVALID_INPUT"
    connect(app, server)
    app.app.state.cloud.saved["access"]["fingerprint"] = "0" * 64
    status = app.post("/cloud/check").json()
    assert "Another server answers" in status["error"]


def test_the_token_is_stored_safely(tmp_path):
    vault = Vault(tmp_path / "access")
    assert vault.load() is None
    vault.save({"token": "very-secret-token"})
    assert vault.load() == {"token": "very-secret-token"}
    import base64
    stored = base64.b64decode((tmp_path / "access").read_bytes())
    if os.name == "nt":
        assert b"very-secret-token" not in stored
    else:
        assert (tmp_path / "access").stat().st_mode & 0o077 == 0
    vault.clear()
    assert vault.load() is None


@pytest.mark.skipif(os.name == "nt", reason="the server is made for Linux")
def test_the_server_program(tmp_path, app):
    data, port = tmp_path / "s", free_port()
    data.mkdir()
    (data / "cloud.json").write_text(json.dumps({"name": "Real process", "address": "203.0.113.7", "port": port}))
    env = {**os.environ, "RESTOREAI_DATA": str(data)}
    run = lambda *words: subprocess.run([sys.executable, "-m", "cloud.job_service", *words], cwd=ROOT, env=env, capture_output=True, text=True, timeout=60)
    assert run("status").returncode == 1
    p = subprocess.Popen([sys.executable, "-m", "cloud.job_service", "run"], cwd=ROOT, env=env, stdout=subprocess.PIPE, text=True)
    try:
        assert "ready" in p.stdout.readline()
        assert (data / "control").stat().st_mode & 0o077 == 0
        text = run("pair").stdout
        assert "203.0.113.7" in text and "█" in text
        code = text.split("Code:")[1].split()[0]
        r = app.post("/cloud/connection", json={"provider": "restoreai_server", "form": {"address": f"127.0.0.1:{port}", "code": code}})
        assert r.json()["connection"]["name"] == "Real process", r.text
        job = wait(app, send(app, media(app, photo(tmp_path))).json()["id"])
        assert job["status"] == "done", job
        assert "1 jobs" in run("status").stdout and "Devices: 1" in run("status").stdout
        assert "lama-opencv" in run("models").stdout
        device = run("devices").stdout.split()[0]
        assert "Removed" in run("remove", device).stdout
        assert app.post("/cloud/check").json()["error"]
    finally:
        p.terminate()
        assert p.wait(20) == 0
