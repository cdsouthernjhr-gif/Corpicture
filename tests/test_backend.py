import json
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import pytest
from fastapi.testclient import TestClient
from PIL import Image

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))
from ai_engine.image import repair, upscale  # noqa: E402
from ai_engine.inference import probe as inference_probe  # noqa: E402
from windows_engine.processing import hardware, jobs  # noqa: E402
from windows_engine.storage import temp as storage  # noqa: E402
from windows_engine.api.app import create_app  # noqa: E402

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
        jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale", "params": {"scale": 2}}).json()["id"]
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
            upscale.upscale(s, src, folder, tmp_path / "out", {"scale": 4}, tile, lambda *_: None)), int))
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
    want = upscale.upscale(Counting(), src, full, tmp_path / "out", {"scale": 4}, 64, lambda *_: None)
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
    got = upscale.upscale(Counting(), src, part, tmp_path / "out", {"scale": 4}, 64, lambda *_: None)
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
    assert [m["path"] for m in json.loads(target.read_text(encoding="utf-8"))["media"]] == [str(src)]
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
    p = subprocess.Popen([sys.executable, "-m", "windows_engine.api.server"], cwd=BACKEND, text=True,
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
    out = subprocess.run([sys.executable, "-m", "windows_engine.api.server", "--clean-temp"], cwd=BACKEND, text=True,
                         capture_output=True, env={**os.environ, "RESTOREAI_DATA": str(tmp_path)})
    assert out.returncode == 0, out.stderr
    assert not old.exists()


# --- repair and colour ---

class FlatFill:
    """Stands in for LaMa in tests of the surrounding code: fills with the mean of the intact part."""

    def __init__(self):
        self.runs = 0

    def run(self, _, x):
        self.runs += 1
        img, hole = x["image"][0], x["mask"][0, 0] > 0
        assert img.shape == (3, 512, 512) and not hole.all()
        out = img * 255
        out[:, hole] = out[:, ~hole].mean(axis=1, keepdims=True)
        return [out[None]]


@pytest.mark.parametrize("size", [(300, 200), (900, 1400)])
def test_repair_changes_only_marked_pixels(size):
    h, w = size
    rgb = np.full((h, w, 3), 120, np.uint8)
    rgb[::7] = 100
    mask = repair.build_mask(rgb, {"auto": False, "strokes": [
        {"points": [5, 5, w - 5, h - 5], "width": 9, "erase": False},      # long scratch
        {"points": [w * 0.7, h * 0.3], "width": h // 2, "erase": False},   # large hole
        {"points": [5, 5, 20, 20], "width": 30, "erase": True}]})
    assert mask[10, 10] == 0 and mask[int(h * 0.3), int(w * 0.7)] == 255
    broken = rgb.copy()
    broken[mask > 0] = 255
    fixed = repair.inpaint(FlatFill(), broken, mask)
    assert np.array_equal(fixed[mask == 0], broken[mask == 0])
    assert fixed[mask > 0].max() < 200  # nothing marked was left unrepaired


def test_scratches_are_suggested():
    import cv2
    rgb = np.tile(np.linspace(40, 120, 600, dtype=np.uint8)[None, :, None], (400, 1, 3))
    assert repair.find_damage(rgb).max() == 0
    truth = np.zeros((400, 600), np.uint8)
    cv2.line(truth, (50, 40), (500, 330), 255, 3)
    rgb[truth > 0] = 240
    found = repair.find_damage(rgb) > 0
    assert found[truth > 0].mean() > 0.9
    assert found.mean() < 0.03


def test_bent_and_branching_cracks_are_suggested():
    from skimage import data
    from tests.cracks import crack, score
    photo = data.astronaut()
    assert (repair.find_damage(photo) > 0).mean() < 0.03  # lips, eyes, hair and edges are not damage
    broken, truth = crack(photo, 2)
    part, right = score(repair.find_damage(broken) > 0, truth)
    assert part > 0.7 and right > 0.6


def test_damage_endpoint_and_parameter_checks(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    assert api.post(f"/media/{media['id']}/damage", json={"sensitivity": 0.5}).json()["png"]
    for kind, params in (("photo_upscale", {"scale": 9}), ("photo_colorize", {"strength": 5}),
                         ("photo_repair", {"strokes": [{"points": [1, 2, 3], "width": 5}]}), ("other", {})):
        r = api.post("/jobs", json={"media_id": media["id"], "type": kind, "params": params})
        assert r.status_code == 422, r.text


def test_missing_model_is_explained(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_colorize"}).json()["id"]
    assert "Install it" in wait(api, jid, "failed")["error"]


def model_state(c, mid):
    return next(m for m in c.get("/models").json() if m["id"] == mid)


def wait_download(c, mid, seconds=300):
    end = time.time() + seconds
    while model_state(c, mid)["progress"] is not None and time.time() < end:
        time.sleep(0.1)
    return model_state(c, mid)


def test_model_install_checks_the_file(api, tmp_path):
    import hashlib
    good, bad = tmp_path / "good.onnx", tmp_path / "bad.onnx"
    good.write_bytes(b"model" * 1000)
    bad.write_bytes(b"wrong" * 1000)
    item = api.app.state.models.items["lama-opencv"]
    item.update(file_size_bytes=5000, sha256=hashlib.sha256(good.read_bytes()).hexdigest(), download_url=bad.as_uri())
    assert api.post("/models/lama-opencv/install").status_code == 202
    state = wait_download(api, "lama-opencv")
    assert not state["installed"] and "damaged" in state["install_error"]
    item["download_url"] = (tmp_path / "missing").as_uri()
    api.post("/models/lama-opencv/install")
    assert "can be continued" in wait_download(api, "lama-opencv")["install_error"]
    item["download_url"] = good.as_uri()
    api.post("/models/lama-opencv/install")
    state = wait_download(api, "lama-opencv")
    assert state["installed"] and state["install_error"] is None
    assert api.post("/models/lama-opencv/install").status_code == 409
    assert api.delete("/models/lama-opencv").status_code == 200 and not model_state(api, "lama-opencv")["installed"]
    assert api.delete("/models/realesr-general-x4v3").status_code == 409
    assert api.post("/models/codeformer/install").status_code == 409


def test_clean_keeps_the_size(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale", "params": {"scale": 1}}).json()["id"]
    job = wait(api, jid, "done", "failed")
    assert job["status"] == "done", job
    assert Image.open(job["output_path"]).size == (150, 110) and "_clean" in job["output_path"]


@pytest.mark.skipif("RESTOREAI_TEST_DOWNLOADS" not in __import__("os").environ, reason="downloads 230 MB")
def test_real_models_install_and_restore(api, tmp_path):
    """Downloads LaMa and DDColor like the app does, then repairs and colours a photo."""
    for mid in ("lama-opencv", "ddcolor-tiny-fp16"):
        api.post(f"/models/{mid}/install")
        assert wait_download(api, mid)["installed"], model_state(api, mid)
    clean = np.asarray(Image.open(photo(tmp_path / "clean.png", 700, 600))).copy()
    broken = clean.copy()
    broken[295:301, 50:650] = 255
    Image.fromarray(broken).save(tmp_path / "broken.png")
    pid, media = add_photo(api, tmp_path / "broken.png")
    stroke = {"points": [45, 298, 655, 298], "width": 12}
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_repair", "params": {"strokes": [stroke]}}).json()["id"]
    job = wait(api, jid, "done", "failed")
    assert job["status"] == "done", job
    fixed = np.asarray(Image.open(job["output_path"])).astype(int)
    assert np.abs(fixed[295:301, 50:650] - clean[295:301, 50:650]).mean() < 12
    media = api.post(f"/projects/{pid}/media", json={"path": job["output_path"]}).json()
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_colorize"}).json()["id"]
    job = wait(api, jid, "done", "failed")
    assert job["status"] == "done", job
    assert Image.open(job["output_path"]).size == (700, 600) and job["stats"]["peak_ram_mb"] < 2500, job


# --- faces and colour by hand ---

class Dark:
    """Stands in for GFPGAN in tests of the surrounding code."""

    def run(self, _, x):
        assert x["input"].shape == (1, 3, 512, 512)
        return [np.full((1, 3, 512, 512), -1, np.float32)]


@pytest.mark.parametrize("scale", [0.5, 1, 6])
def test_face_change_stays_at_the_face(scale):
    from ai_engine.image import faces
    points = (faces.TEMPLATE / 4 + 60) * scale
    rgb = np.full((int(300 * scale), int(260 * scale), 3), 200, np.uint8)
    faces.restore_face(Dark(), rgb, points, 1.0)
    x, y = points[2].astype(int)
    assert rgb[y, x].max() < 5
    outside = rgb.copy()
    outside[int(60 * scale):int(188 * scale), int(60 * scale):int(188 * scale)] = 200
    assert (outside == 200).all()


def test_face_at_the_photo_edge():
    from ai_engine.image import faces
    rgb = np.full((100, 100, 3), 200, np.uint8)
    faces.restore_face(Dark(), rgb, faces.TEMPLATE / 4 - 50, 1.0)
    assert rgb[5, 5].max() < 100 and rgb[95, 95].min() == 200


def test_no_face_is_explained(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    assert api.get(f"/media/{media['id']}/faces").json() == []


def test_tint_changes_colour_but_not_light(api, tmp_path):
    import cv2
    gray = np.repeat(np.tile(np.linspace(30, 220, 200, dtype=np.uint8), (150, 1))[..., None], 3, axis=2)
    Image.fromarray(gray).save(tmp_path / "g.png")
    _, media = add_photo(api, tmp_path / "g.png")
    body = {"media_id": media["id"], "type": "photo_tint", "params": {"strokes": []}}
    assert "painted" in wait(api, api.post("/jobs", json=body).json()["id"], "failed")["error"]
    body["params"]["strokes"] = [{"points": [20, 75, 180, 75], "width": 40, "color": "#c03020"},
                                 {"points": [150, 75, 180, 75], "width": 60, "erase": True}]
    job = wait(api, api.post("/jobs", json=body).json()["id"], "done", "failed")
    assert job["status"] == "done", job
    out = np.asarray(Image.open(job["output_path"]))
    assert out[75, 90, 0] > out[75, 90, 2] + 40  # red
    assert np.array_equal(out[:40], gray[:40]) and np.array_equal(out[75, 165:], gray[75, 165:])
    light = [cv2.cvtColor(a, cv2.COLOR_RGB2LAB)[..., 0].astype(int) for a in (out, gray)]
    assert np.abs(light[0] - light[1]).max() <= 4


def gray_photo(path):
    gray = np.repeat(np.tile(np.linspace(30, 220, 400, dtype=np.uint8), (300, 1))[..., None], 3, axis=2)
    Image.fromarray(gray).save(path)
    return gray


def picture(answer):
    import base64
    import io
    return np.asarray(Image.open(io.BytesIO(base64.b64decode(answer.json()["jpeg"])))).astype(int)


def test_the_app_does_not_ask_for_tools_it_brings_itself(api):
    import json
    checks = [{"name": n, "status": "WARN", "detail": "not found"} for n in ("CPU AVX2", "Python 3.11-3.13 64-bit", "Git")]
    report = {"cpu": {}, "ram": {"total_gb": 8}, "checks": checks,
              "tools": [{"name": "Python 3.11-3.13 64-bit", "found": False}, {"name": "Git", "found": False}]}
    api.app.state.queue.db.execute("INSERT INTO hardware_profiles (report, inference, at) VALUES (?,?,?)",
                                   json.dumps(report), "{}", "2999-01-01T00:00:00")
    assert [c["name"] for c in api.get("/hardware").json()["report"]["checks"]] == ["CPU AVX2"]


def test_color_settings_are_shown_without_the_model(api, tmp_path):
    """The estimate of the AI is kept, so the sliders and a new version need no model. None is installed here."""
    from ai_engine.image import colorize
    gray_photo(tmp_path / "g.png")
    _, media = add_photo(api, tmp_path / "g.png")
    url, look = f"/media/{media['id']}/color/preview", {"strength": 1, "saturation": 0, "warmth": 0}
    r = api.post(url, json=look)
    assert r.status_code == 409 and "Add color once" in r.json()["detail"]
    ab = np.zeros((4, 512, 512, 2), np.float32)  # the first way gave no colors
    ab[1, ..., 0] = 30  # red
    ab[3, ..., 1] = -40  # blue
    colorize.keep(api.app.state.queue.colors, tmp_path / "g.png", ab)
    strong, soft = (picture(api.post(url, json={**look, "strength": v})) for v in (1, 0.4))
    choice = api.get(f"/media/{media['id']}/color/versions").json()
    assert [v["version"] for v in choice] == [1, 3] and max(choice[0]["width"], choice[0]["height"]) <= 240
    blue = picture(api.post(url, json={**look, "version": 3}))[150, 200]
    assert blue[2] > blue[0] + 30
    red = [(p[150, 200, 0] - p[150, 200, 1]) for p in (soft, strong)]
    assert 5 < red[0] < red[1] - 15
    body = {"media_id": media["id"], "type": "photo_colorize", "params": look}
    job = wait(api, api.post("/jobs", json=body).json()["id"], "done", "failed")
    assert job["status"] == "done", job
    assert np.abs(np.asarray(Image.open(job["output_path"])).astype(int)[150, 200] - strong[150, 200]).max() < 8
    gray_photo(tmp_path / "g.png")
    import os
    os.utime(tmp_path / "g.png", (1, 1))  # another photo in the same place
    assert api.post(url, json=look).status_code == 409
    assert api.delete(f"/media/{media['id']}").status_code == 204
    assert not list(tmp_path.rglob("colors/*.npy"))  # nothing is kept about a photo that was taken out


def test_a_faded_photo_gets_contrast_and_gray_faces_get_skin():
    from ai_engine.image import colorize
    x = np.linspace(110, 170, 1200).round().astype(np.uint8)  # neither black nor white
    faded = np.repeat(np.repeat(x[None], 900, 0)[..., None], 3, 2)
    ab = np.zeros((512, 512, 2), np.float32)
    ab[..., 0] = 6  # weak
    p = {"strength": 1, "saturation": 0, "warmth": 0}
    plain = colorize.finish(faded, ab, p, []).astype(int)
    revived = colorize.finish(faded, ab, {**p, "revive": 1}, []).astype(int)
    assert np.ptp(revived[450].mean(-1)) > 1.5 * np.ptp(plain[450].mean(-1))
    tint = lambda a: a[450, 600, 0] - a[450, 600, 1]  # noqa: E731
    assert tint(revived) > 1.4 * tint(plain) > 0
    small = colorize.finish(faded[::3, ::3], ab, {**p, "revive": 1}, []).astype(int)
    assert abs(small[150, 200] - revived[450, 600]).max() <= 8  # the preview shows what will be saved
    box, blue, good = [[0.4, 0.4, 0.2, 0.2]], np.float32([5, -20]) + ab * 0, np.float32([17, 18]) + ab * 0
    gray = np.full((512, 512), 65, np.float32)
    face, kept = (colorize.natural_skin(c, gray, box, 0.8) for c in (blue, good))
    assert face[256, 256].min() > 8 and (face[20, 20] == blue[20, 20]).all()  # only the face
    assert np.abs(kept - good).max() < 2  # a good color stays


def faded_film():
    """A scene as a scan of old film: bright sides, and a blue layer with an inverted, weak picture."""
    rng = np.random.default_rng(3)
    scene = np.full((400, 600, 3), 0.85)
    for _ in range(60):
        x, y, w, h = rng.integers(0, 540), rng.integers(0, 340), rng.integers(20, 80), rng.integers(20, 80)
        scene[y:y + h, x:x + w] = rng.uniform(0.05, 0.9) * rng.uniform(0.75, 1, 3)
    scene[150:250, 250:350] = 0.95  # a white shirt
    scene[20:60, 20:80] = 0.03
    side = np.abs(np.linspace(-1, 1, 600))[None, :, None] ** 2
    x = scene * (0.75 - 0.3 * side) + 0.05 + 0.3 * side
    x[..., 2] = 0.45 - 0.2 * scene[..., 0] + 0.3 * side[..., 0]
    return scene, (x.clip(0, 1) * 255).round().astype(np.uint8)


def test_film_with_a_lost_layer(api, tmp_path):
    from ai_engine.image import film
    scene, scan = faded_film()
    assert film.broken_layer(scan / np.float32(255)) == 2
    assert film.broken_layer(scene.astype(np.float32)) is None
    Image.fromarray(scan).save(tmp_path / "f.png")
    _, media = add_photo(api, tmp_path / "f.png")
    url, p = f"/media/{media['id']}/film/preview", {"ai": 0, "skin": 0}
    r = api.post(url, json=p)
    assert (r.json()["lost"], r.json()["ai_ready"]) == ("blue", False)
    before, after = scan[200, 300].astype(int), picture(r)[200, 300]
    assert np.ptp(before) > 80 and np.ptp(after) < 40 and after.min() > 190  # the yellow shirt is white
    dark = picture(r)[40, 50]
    assert dark.max() < 70
    red = {"x": 0.5, "y": 0.5, "kind": "color", "color": "#c03028"}
    marked = picture(api.post(url, json={**p, "points": [red]}))
    assert marked[200, 300, 0] - marked[200, 300, 1] > 8 and abs(marked[40, 50] - dark).max() < 12
    assert api.post(url, json={**p, "points": [{"x": 0.5, "y": 0.5, "kind": "color"}]}).status_code == 422
    # Without the AI no model is needed; the result is what the preview showed.
    body = {"media_id": media["id"], "type": "photo_film", "params": {**p, "points": [red]}}
    job = wait(api, api.post("/jobs", json=body).json()["id"], "done", "failed")
    assert job["status"] == "done", job
    out = np.asarray(Image.open(job["output_path"])).astype(int)
    assert np.abs(out - marked).mean() < 3
    body["params"]["ai"] = 0.8
    job = wait(api, api.post("/jobs", json=body).json()["id"], "done", "failed")
    assert job["error_code"] == "MODEL_MISSING"
    # What the AI saw is kept next to the colors of the other tool, and used again.
    colors, ab = api.app.state.queue.colors, np.zeros((512, 512, 2), np.float32) + np.float32([0, 25])
    from ai_engine.image import colorize
    colorize.keep(colors, tmp_path / "f.png", np.stack([ab] * 4))
    colorize.write(film._kept_file(colors, tmp_path / "f.png", "auto"), ab)
    assert colorize.kept(colors, tmp_path / "f.png") is not None
    assert api.post(url, json={**p, "ai": 1}).json()["ai_ready"]
    job = wait(api, api.post("/jobs", json=body).json()["id"], "done", "failed")
    assert job["status"] == "done", job
    api.delete(f"/media/{media['id']}")
    assert not list(tmp_path.rglob("colors/*"))


def test_film_is_cleaned(api, tmp_path):
    from ai_engine.image import film, film_clean
    _, scan = faded_film()
    rng = np.random.default_rng(1)
    clean = (scan + rng.normal(0, 2, scan.shape)).clip(0, 255)
    dirty, places = clean.copy(), [(60, 300), (120, 480), (200, 300), (330, 150), (370, 420)]
    for y, x in places:
        dirty[y - 1:y + 2, x - 1:x + 2] = np.maximum(dirty[y - 1:y + 2, x - 1:x + 2] + 70, 235)
    dirty[:, 401] += 4  # a faint line from top to bottom
    clean, dirty = (x.clip(0, 255).round().astype(np.uint8) for x in (clean, dirty))
    Image.fromarray(dirty).save(tmp_path / "d.png")
    plain = {**film.PLAIN, "dust": 0.5}
    lost = film.seen(tmp_path / "d.png", "auto")[3]
    assert lost == 2
    small, cleaner = film.cleaned(tmp_path / "d.png", plain, lost)
    at = lambda x: np.array([x[y, c, :2].astype(int) for y, c in places])  # noqa: E731
    assert np.abs(at(dirty) - at(clean)).mean() > 30 and np.abs(at(small) - at(clean)).mean() < 12
    assert cleaner.mask.mean() < 0.03
    # A larger scan is cleaned in rows with what was found in the small one.
    large = np.repeat(np.repeat(dirty, 2, 0), 2, 1)
    rows = np.concatenate([cleaner.apply(large[y:y + 100], y, 800) for y in range(0, 800, 100)])
    assert np.abs(at(rows[::2, ::2]) - at(clean)).mean() < 25
    line = lambda x: (x[:, 401].astype(float) - (x[:, 397].astype(float) + x[:, 405]) / 2)[:, :2].mean()  # noqa: E731
    left = line(film.cleaned(tmp_path / "d.png", {**plain, "lines": 1}, lost)[0]) - line(clean)
    assert line(dirty) - line(clean) > 3 and abs(left) < 0.5 * (line(dirty) - line(clean))
    assert film.cleaned(tmp_path / "d.png", film.PLAIN, lost)[1] is None
    calm = film_clean.smooth(dirty, 0.8, lost)
    assert film_clean.grain(calm)[0] < film_clean.grain(dirty)[0] * 0.7
    # The red marks are only shown, and a small mark changes only its surroundings.
    _, media = add_photo(api, tmp_path / "d.png")
    url, p = f"/media/{media['id']}/film/preview", {"ai": 0, "skin": 0}
    a, b = picture(api.post(url, json=p)), picture(api.post(url + "?marks=true", json=p))
    assert b[60, 300, 0] - b[60, 300, 1] > 120 and np.abs(a - b)[200:240, 20:60].mean() < 6
    changed = []
    for size in (0.05, 0.5):
        point = {"x": 0.5, "y": 0.5, "kind": "color", "color": "#c03028", "size": size}
        changed.append((np.abs(picture(api.post(url, json={**p, "points": [point]})) - a).max(2) > 12).mean())
    assert 0 < changed[0] < changed[1] / 2
    assert api.post(url, json={**p, "points": [{**point, "size": 2}]}).status_code == 422


def test_a_result_without_colors_is_not_saved(tmp_path):
    from ai_engine.core.errors import JobError
    from ai_engine.image import colorize
    gray_photo(tmp_path / "g.png")

    class Broken:
        def run(self, _, x):
            out = np.zeros((1, 2, 512, 512), np.float32)
            out[..., :40, -40:] = 50  # only a corner
            return [out]

    job = {"id": 1, "source": str(tmp_path / "g.png"), "out_dir": str(tmp_path / "out"), "colors": str(tmp_path / "colors"),
           "params": {"strength": 1, "saturation": 0, "warmth": 0}}
    with pytest.raises(JobError) as e:
        colorize.run(Broken(), job, lambda *_: None, lambda: None)
    asked = []

    class Shy(Broken):
        def run(self, _, x):
            asked.append(float(x["input"].mean()))
            return [np.full((1, 2, 512, 512), 20, np.float32)] if len(asked) > 1 else super().run(_, x)

    assert e.value.code == "NO_COLORS" and not (tmp_path / "out").exists() and not (tmp_path / "colors").exists()
    colorize.run(Shy(), {**job, "colors": None}, lambda *_: None, lambda: None)
    assert len(asked) == 2 and asked[1] < asked[0] - 0.05  # it looked again at a darker photo, and no more than needed


def test_painted_colors_are_previewed_and_suggested(api, tmp_path):
    from ai_engine.image import colorize
    gray_photo(tmp_path / "g.png")
    _, media = add_photo(api, tmp_path / "g.png")
    stroke = {"points": [100, 150, 300, 150], "width": 40, "color": "#c03020"}
    seen = picture(api.post(f"/media/{media['id']}/tint/preview", json={"strokes": [stroke]}))
    assert seen[150, 200, 0] > seen[150, 200, 2] + 40 and np.ptp(seen[30, 200]) < 6
    dark = {"stroke": {**stroke, "points": [20, 150]}}
    answer = api.post(f"/media/{media['id']}/tint/suggest", json=dark).json()
    assert answer["color"] is None and answer["light"] < 30
    ab = np.zeros((4, 512, 512, 2), np.float32)
    ab[..., 1] = -40  # blue
    colorize.keep(api.app.state.queue.colors, tmp_path / "g.png", ab)
    color = api.post(f"/media/{media['id']}/tint/suggest", json={"stroke": stroke}).json()["color"]
    assert int(color[5:7], 16) > int(color[1:3], 16) + 40
    outside = {"stroke": {**stroke, "points": [9000, 9000]}}
    assert api.post(f"/media/{media['id']}/tint/suggest", json=outside).status_code == 400


@pytest.mark.skipif("RESTOREAI_TEST_DOWNLOADS" not in __import__("os").environ, reason="downloads 340 MB")
def test_real_face_model(api, tmp_path):
    """The photo is the public domain NASA portrait that comes with scikit-image."""
    import cv2
    data = pytest.importorskip("skimage.data")
    clean = Image.fromarray(data.astronaut()).convert("L")
    clean.resize((171, 171), Image.LANCZOS).resize((512, 512), Image.BICUBIC).save(tmp_path / "p.png")
    api.post("/models/gfpgan-1.4/install")
    assert wait_download(api, "gfpgan-1.4")["installed"], model_state(api, "gfpgan-1.4")
    _, media = add_photo(api, tmp_path / "p.png")
    face, = api.get(f"/media/{media['id']}/faces").json()
    assert not face["small"]
    jid = api.post("/jobs", json={"media_id": media["id"], "type": "photo_face"}).json()["id"]
    job = wait(api, jid, "done", "failed")
    assert job["status"] == "done" and job["stats"]["peak_ram_mb"] < 2000, job
    out, before = np.asarray(Image.open(job["output_path"])).astype(int), np.asarray(Image.open(tmp_path / "p.png"))
    assert np.ptp(out, axis=2).max() == 0  # still black and white
    x, y, w, h = (int(v) for v in face["box"])
    s = np.s_[y:y + h, x:x + w]

    def fine_detail(a):  # without the large edges around the face
        a = a.astype(np.float32)
        return (a - cv2.GaussianBlur(a, (0, 0), 1.5))[h // 4:-h // 4, w // 5:-w // 5].std()

    assert fine_detail(out[s][..., 0]) > fine_detail(before[s]) * 1.3
    assert np.array_equal(out[400:, :, 0], before[400:])
