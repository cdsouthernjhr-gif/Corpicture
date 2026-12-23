import json
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import pytest
from fastapi.testclient import TestClient
from PIL import Image

BACKEND = Path(__file__).resolve().parents[1] / "backend"
sys.path.insert(0, str(BACKEND))
from restoreai import hardware, inference_probe, jobs, storage, upscale  # noqa: E402
from restoreai.api import create_app  # noqa: E402

TOKEN = "test-token"


def photo(path, w=150, h=110):
    y, x = np.mgrid[0:h, 0:w]
    rgb = np.dstack([x * 255 // w, y * 255 // h, (np.sin(x / 9) * np.cos(y / 7) * 100 + 128)]).astype(np.uint8)
    Image.fromarray(rgb).save(path)
    return path


def client(data):
    data.mkdir(exist_ok=True)
    c = TestClient(create_app(data, TOKEN, scan_on_start=False))
    c.headers["x-restoreai-token"] = TOKEN
    return c


@pytest.fixture
def api(tmp_path):
    with client(tmp_path / "data") as c:
        yield c


def add_photo(c, path, name="Family"):
    pid = c.post("/projects", json={"name": name}).json()["id"]
    r = c.post(f"/projects/{pid}/media", json={"path": str(path)})
    assert r.status_code == 201, r.text
    return pid, r.json()


def wait(c, jid, *states, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        job = next(j for j in c.get("/jobs").json() if j["id"] == jid)
        if job["status"] in states:
            return job
        time.sleep(0.05)
    raise AssertionError(f"job is still {job}")


def test_token_is_required(api):
    assert api.get("/health", headers={"x-restoreai-token": "wrong"}).status_code == 401
    assert api.get("/health").json()["ok"]


def test_upscale_keeps_original_and_never_overwrites(api, tmp_path):
    src = photo(tmp_path / "gambar lama é.png")
    before = src.read_bytes()
    pid, media = add_photo(api, src)
    outputs = []
    for _ in range(2):
        jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale", "scale": 2}).json()["id"]
        job = wait(api, jid, "done", "failed")
        assert job["status"] == "done", job
        outputs.append(Path(job["output_path"]))
    assert outputs[0] != outputs[1]
    assert Image.open(outputs[0]).size == (300, 220)
    assert src.read_bytes() == before
    assert api.get("/stats").json()["temp_used_gb"] == 0
    # The result must be the same picture, not just the right size.
    small = np.asarray(Image.open(outputs[0]).resize((150, 110), Image.BOX), float)
    assert np.abs(small - np.asarray(Image.open(src), float)).mean() < 6


def session():
    import onnxruntime as ort
    return ort.InferenceSession(str(inference_probe.MODEL), providers=["CPUExecutionProvider"])


def test_tiles_leave_no_visible_seams(tmp_path):
    src = photo(tmp_path / "a.png")
    s = session()
    results = []
    for tile in (64, 256):
        folder = tmp_path / f"job-{tile}"
        folder.mkdir()
        results.append(np.asarray(Image.open(
            upscale.upscale(s, src, folder, tmp_path / "out", 4, tile, lambda *_: None)), int))
    assert np.abs(results[0] - results[1]).max() <= 12


def test_resume_continues_and_gives_the_same_result(tmp_path):
    src, s = photo(tmp_path / "a.png"), session()
    ran = []

    class Counting:
        def run(self, *a):
            ran.append(1)
            return s.run(*a)

    full, part = tmp_path / "job-1", tmp_path / "job-2"
    full.mkdir(), part.mkdir()
    want = upscale.upscale(Counting(), src, full, tmp_path / "out", 4, 64, lambda *_: None)
    total = len(ran)
    ran.clear()

    # Simulate a stop: the first tiles are finished, the rest was never written.
    (part / "raw.bin").write_bytes((full / "raw.bin").read_bytes())
    state = json.loads((full / "state.json").read_text())
    raw = np.memmap(part / "raw.bin", np.uint8, "r+", shape=(440, 600, 3))
    raw[128:] = 0  # rows after the first row of tiles
    raw.flush()
    raw._mmap.close()
    cols = -(-150 // 32)
    (part / "state.json").write_text(json.dumps({**state, "done": cols}))
    got = upscale.upscale(Counting(), src, part, tmp_path / "out", 4, 64, lambda *_: None)
    assert len(ran) == total - cols
    assert np.array_equal(np.asarray(Image.open(got)), np.asarray(Image.open(want)))


def test_cancel_running_job(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "big.png", 1500, 1200))
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale"}).json()["id"]
    wait(api, jid, "running")
    time.sleep(1.5)
    assert api.post(f"/jobs/{jid}/cancel").status_code == 200
    assert wait(api, jid, "cancelled")["output_path"] is None
    assert not api.app.state.queue.store().path(jid).exists()


def test_interrupted_job_is_found_and_resumed_after_restart(tmp_path):
    data = tmp_path / "data"
    with client(data) as c:
        _, media = add_photo(c, photo(tmp_path / "big.png", 900, 700))
        jid = c.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale"}).json()["id"]
        wait(c, jid, "running")
        time.sleep(1)
    with client(data) as c:  # the app was closed in the middle of the job
        assert wait(c, jid, "interrupted")
        assert c.app.state.queue.store().path(jid).exists()
        assert c.post(f"/jobs/{jid}/resume").status_code == 200
        assert wait(c, jid, "done", "failed", seconds=90)["status"] == "done"


@pytest.mark.parametrize("crash", [False, True])
def test_gpu_failure_falls_back_to_cpu(api, tmp_path, monkeypatch, crash):
    if crash:  # a driver crash ends the process without any message
        real = jobs.JobQueue.worker_command()
        calls = []
        monkeypatch.setattr(jobs.JobQueue, "worker_command", staticmethod(
            lambda: calls.append(1) or ([sys.executable, "-c", "import os; os._exit(99)"] if len(calls) == 1 else real)))
    else:
        monkeypatch.setattr(jobs, "DML", "NoSuchExecutionProvider")
    settings = api.get("/settings").json()
    assert api.put("/settings", json={**settings, "provider": "gpu"}).status_code == 200
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale"}).json()["id"]
    job = wait(api, jid, "done", "failed")
    assert job["status"] == "done", job
    assert job["provider"] == "CPUExecutionProvider" and "Continued on the CPU" in job["note"]


def test_limits_stop_a_job_with_a_clear_message(api, tmp_path):
    settings = api.get("/settings").json()
    api.put("/settings", json={**settings, "ram_limit_gb": 1})
    _, media = add_photo(api, photo(tmp_path / "large.png", 3000, 2500))
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale"}).json()["id"]
    assert "above the limit" in wait(api, jid, "failed")["error"]


def test_temp_store(tmp_path):
    store = storage.TempStore(tmp_path, 1000)
    mine = tmp_path / "restoreai-temp" / "my notes.txt"
    mine.write_text("keep")
    (store.reserve(1, 500) / "x").write_bytes(b"0" * 500)
    with pytest.raises(storage.StorageError, match="above the limit"):
        store.reserve(2, 600)
    store.reserve(2, 400)
    assert store.clean({2}) == 500
    assert not store.path(1).exists() and store.path(2).exists() and mine.exists()


def test_temp_store_checks_free_disk(tmp_path, monkeypatch):
    store = storage.TempStore(tmp_path, 10**15)
    monkeypatch.setattr(store, "free", lambda: storage.KEEP_FREE + 10)
    with pytest.raises(storage.StorageError, match="Not enough disk space"):
        store.reserve(1, 11)


def test_projects(api, tmp_path):
    src = photo(tmp_path / "a.png")
    pid, _ = add_photo(api, src)
    copy = api.post(f"/projects/{pid}/duplicate").json()
    assert copy["name"] == "Family (copy)"
    assert api.get(f"/projects/{copy['id']}").json()["media"][0]["path"] == str(src)
    target = tmp_path / "export.json"
    assert api.post(f"/projects/{pid}/export", json={"path": str(target)}).status_code == 200
    assert json.loads(target.read_text(encoding="utf-8"))["media"] == [str(src)]
    assert api.post(f"/projects/{pid}/export", json={"path": str(target)}).status_code == 409
    assert api.delete(f"/projects/{pid}").status_code == 204
    assert api.get(f"/projects/{pid}").status_code == 404 and src.exists()


def test_bad_input_is_refused(api, tmp_path):
    pid = api.post("/projects", json={"name": "x"}).json()["id"]
    text = tmp_path / "note.jpg"
    text.write_text("not a photo")
    assert api.post(f"/projects/{pid}/media", json={"path": str(text)}).status_code == 415
    assert api.post(f"/projects/{pid}/media", json={"path": str(tmp_path / "none.jpg")}).status_code == 400
    assert api.post("/projects", json={"name": "  "}).status_code == 422
    assert api.put("/settings", json={"ram_limit_gb": 99}).status_code == 422


def test_events_are_sent(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    with api.websocket_connect("/events", headers={"x-restoreai-token": TOKEN}) as ws:
        api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale"})
        seen = []
        while not (seen and seen[-1].get("job", {}).get("status") in ("done", "failed")):
            seen.append(ws.receive_json())
    assert seen[-1]["job"]["status"] == "done"
    assert any(e["type"] == "progress" for e in seen)


def test_hardware_scan(api):
    api.post("/hardware/scan")
    end = time.time() + 120
    while (hw := api.get("/hardware").json())["scanning"] and time.time() < end:
        time.sleep(0.2)
    assert hw["error"] is None and hw["report"]["ram"]["total_gb"] > 0
    assert hw["inference"]["selected"] and hw["recommended_profile"] in ("lite", "balanced")


def test_recommended_profile():
    def report(cores, avx2, ram):
        return {"cpu": {"physical_cores": cores, "avx2": avx2}, "ram": {"total_gb": ram}}
    assert hardware.recommend_profile(report(4, True, 15.8)) == "balanced"
    assert hardware.recommend_profile(report(2, True, 15.8)) == "lite"
    assert hardware.recommend_profile(report(4, False, 15.8)) == "lite"
    assert hardware.recommend_profile(report(4, True, 8)) == "lite"


def start_server(data, parent_pid):
    import os
    p = subprocess.Popen([sys.executable, "-m", "restoreai.server"], cwd=BACKEND, text=True,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={**os.environ, "RESTOREAI_DATA": str(data),
                                                                     "RESTOREAI_PARENT_PID": str(parent_pid)})
    return p, json.loads(p.stdout.readline())


def test_server_process_starts_once_and_stops_with_its_parent(tmp_path):
    app = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(120)"])
    p, ready = start_server(tmp_path, app.pid)
    assert ready["port"] and ready["token"]
    second, answer = start_server(tmp_path, app.pid)
    assert "already running" in answer["error"] and second.wait(20) == 5
    assert p.poll() is None
    app.kill()
    app.wait()
    assert p.wait(30) == 0


def test_clean_temp_command(tmp_path):
    import os
    old = tmp_path / "restoreai-temp" / "job-7"
    old.mkdir(parents=True)
    (old / "raw.bin").write_bytes(b"x")
    out = subprocess.run([sys.executable, "-m", "restoreai.server", "--clean-temp"], cwd=BACKEND, text=True,
                         capture_output=True, env={**os.environ, "RESTOREAI_DATA": str(tmp_path)})
    assert out.returncode == 0, out.stderr
    assert not old.exists()
