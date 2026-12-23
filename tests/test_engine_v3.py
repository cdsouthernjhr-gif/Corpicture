"""Photo editor, target sizes, export options, error codes, logs, backups, project files, pausing downloads."""
import base64
import hashlib
import io
import json
import re
import sys
import threading
import time
from fractions import Fraction
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
from test_backend import add_photo, api, client, model_state, photo, wait, wait_download  # noqa: E402,F401
from test_video import add_video, clip, numbers, restore  # noqa: E402,F401
from ai_engine.core.errors import CODES, JobError  # noqa: E402
from ai_engine.image import edit, upscale  # noqa: E402
from ai_engine.video import media as video  # noqa: E402
from windows_engine.storage import portable  # noqa: E402

PLAIN = dict(crop=None, rotate=0, exposure=0, brightness=0, contrast=0, auto_white_balance=False, temperature=0, tint=0,
             saturation=0, sharpness=0, denoise=0)


def run_photo(c, media, kind, params):
    r = c.post("/jobs", json={"media_id": media["id"], "type": kind, "params": params})
    assert r.status_code == 201, r.text
    return wait(c, r.json()["id"], "done", "failed")


def test_edit_does_what_it_says(tmp_path):
    rgb = np.asarray(Image.open(photo(tmp_path / "a.png", 900, 700)))
    same = edit.edit(rgb, PLAIN)
    assert np.abs(same.astype(int) - rgb).max() <= 1
    cut = edit.edit(rgb, {**PLAIN, "crop": [100, 50, 300, 200]})
    assert np.abs(cut.astype(int) - rgb[50:250, 100:400]).max() <= 1
    turned = edit.edit(rgb, {**PLAIN, "rotate": 90})
    assert turned.shape == (900, 700, 3) and np.abs(turned[0, -1].astype(int) - rgb[0, 0]).max() <= 1  # clockwise
    assert edit.edit(rgb, {**PLAIN, "exposure": 1}).mean() > rgb.mean() + 20
    gray = edit.edit(rgb, {**PLAIN, "saturation": -1})
    assert np.ptp(gray.astype(int), axis=2).max() <= 2
    warm = edit.edit(rgb, {**PLAIN, "temperature": 0.5}).astype(int) - rgb
    assert warm[..., 0].mean() > 2 and warm[..., 2].mean() < -2


def test_edit_removes_a_colour_cast_and_noise(tmp_path):
    rng = np.random.default_rng(0)
    clean = np.full((600, 800, 3), 130.0) + np.linspace(-60, 60, 800)[None, :, None]
    cast = (clean * [1.0, 0.8, 0.6]).clip(0, 255).astype(np.uint8)
    fixed = edit.edit(cast, {**PLAIN, "auto_white_balance": True}).astype(float)
    assert np.ptp(fixed.mean((0, 1))) < np.ptp(cast.mean((0, 1))) / 3
    noisy = (clean + rng.normal(0, 8, clean.shape)).clip(0, 255).astype(np.uint8)
    calm = edit.edit(noisy, {**PLAIN, "denoise": 0.8}).astype(float)
    assert (calm - clean).std() < (noisy - clean).std() * 0.6
    # Strips must not leave seams.
    rows = np.abs(np.diff(calm.mean((1, 2))))
    assert rows[508:516].max() < 3 * np.median(rows) + 0.5


def test_edit_job_and_preview(api, tmp_path):
    src = photo(tmp_path / "a.png", 2000, 1000)
    before = src.read_bytes()
    _, media = add_photo(api, src)
    p = {"crop": [0, 0, 1000, 1000], "rotate": 90, "brightness": 0.2}
    r = api.post(f"/media/{media['id']}/edit/preview", json=p).json()
    small = Image.open(io.BytesIO(base64.b64decode(r["jpeg"])))
    assert small.size == (r["width"], r["height"]) == (700, 700)
    job = run_photo(api, media, "photo_edit", p)
    assert job["status"] == "done", job
    out = Image.open(job["output_path"])
    assert out.size == (1000, 1000) and src.read_bytes() == before
    assert abs(np.asarray(out).mean() - np.asarray(small).mean()) < 3  # the preview shows the real result
    assert api.post(f"/media/{media['id']}/edit/preview", json={"rotate": 45}).status_code == 422


@pytest.mark.parametrize("params, size", [
    ({"width": 1920, "height": 1080}, (1440, 1080)), ({"width": 1000}, (1000, 750)),
    ({"width": 1200, "height": 600, "keep_aspect": False}, (1200, 600)), ({"scale": 3}, (1200, 900))])
def test_target_sizes(params, size):
    assert upscale.output_size(400, 300, params) == size


def test_upscale_to_a_size(api, tmp_path):
    _, media = add_photo(api, photo(tmp_path / "a.png"))
    job = run_photo(api, media, "photo_upscale", {"width": 400, "height": 400})
    assert Image.open(job["output_path"]).size == (400, 293)
    r = api.post("/jobs", json={"media_id": media["id"], "type": "photo_upscale", "params": {"width": 3840, "height": 2160}})
    assert r.status_code == 400 and r.json()["code"] == "INVALID_INPUT" and "600 × 440" in r.json()["detail"]


def test_errors_explain_themselves(api, tmp_path):
    src = photo(tmp_path / "a.png")
    _, media = add_photo(api, src)
    job = run_photo(api, media, "photo_repair", {"auto": True})
    assert job["status"] == "failed" and job["help"]["code"] == "MODEL_MISSING" and job["help"]["fix"] and job["help"]["retry"]
    src.rename(tmp_path / "moved.png")
    job = run_photo(api, media, "photo_upscale", {"scale": 2})
    assert job["error_code"] == "FILE_MISSING"
    assert api.get(f"/projects/{media['project_id']}").json()["media"][0]["missing"]
    assert api.get("/projects/99").json()["code"] == "NOT_FOUND"
    with pytest.raises(AssertionError):
        JobError("x", "NO_SUCH_CODE")
    log = Path(api.get("/storage").json()["logs"]) / "restoreai.log"
    text = log.read_text(encoding="utf-8")
    assert "MODEL_MISSING" in text and "a.png" not in text and "test-token" not in text
    assert all(len(v) == 3 for v in CODES.values())


# --- video export ---

def test_export_options(api, clip, tmp_path):
    _, mid = add_video(api, clip)
    folder = tmp_path / "films"
    folder.mkdir()
    out = restore(api, mid, export={"codec": "h265", "quality": "small", "fps": "30", "audio": "none", "folder": str(folder)})
    info = video.probe(out)
    assert out.parent == folder and info["codec"] == "hevc" and info["audio"] is None and info["fps"] == "30"
    # 120 pictures at 25 fps last 4.8 s, which is 144 pictures at 30 fps; every original one is shown, in order.
    got = numbers(out)
    assert len(got) == 144 and got == sorted(got) and set(got) == set(range(120))
    slow = restore(api, mid, export={"fps": "24000/1001", "bitrate_kbps": 300})
    info = video.probe(slow)
    assert info["audio"] and abs(info["duration"] - 4.8) < 0.15 and Fraction(info["fps"]) == Fraction(24000, 1001)
    assert video.count_frames(slow) == 116
    assert slow.stat().st_size * 8 / 4.8 < 900_000
    big = restore(api, mid, fps_factor=2, export={"fps": "50"})
    assert video.count_frames(big) == 240


def test_estimate(api, clip):
    _, mid = add_video(api, clip)
    small = api.post(f"/media/{mid}/estimate", json={}).json()
    big = api.post(f"/media/{mid}/estimate", json={"height": 2160, "settings": {"enhance": True}}).json()
    assert big["temp_gb"] > small["temp_gb"] and big["ram_gb"] > small["ram_gb"] and big["models"]
    assert not [j for j in api.get("/jobs").json() if j["type"] == "video_restore"]


# --- models ---

class Server(BaseHTTPRequestHandler):
    data, asked, slow = b"", [], True

    def do_GET(self):
        start = int(m[1]) if (m := re.match(r"bytes=(\d+)-", self.headers.get("Range", ""))) else 0
        self.asked.append(start)
        self.send_response(206 if start else 200)
        self.send_header("Content-Length", str(len(self.data) - start))
        self.end_headers()
        try:
            for i in range(start, len(self.data), 262144):
                self.wfile.write(self.data[i:i + 262144])
                if Server.slow:
                    time.sleep(0.05)
        except OSError:
            pass

    def log_message(self, *_):
        pass


def test_download_pauses_and_continues(api):
    Server.data, Server.asked, Server.slow = bytes(range(256)) * 32768, [], True  # 8 MB
    server = ThreadingHTTPServer(("127.0.0.1", 0), Server)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        mid = "lama-opencv"
        api.app.state.models.items[mid].update(
            file_size_bytes=len(Server.data), sha256=hashlib.sha256(Server.data).hexdigest(),
            download_url=f"http://127.0.0.1:{server.server_port}/m")
        api.post(f"/models/{mid}/install")
        while (model_state(api, mid)["progress"] or 0) < 0.2:
            time.sleep(0.02)
        api.post(f"/models/{mid}/pause")
        state = wait_download(api, mid)
        assert not state["installed"] and 0.1 < state["partial"] < 1 and state["install_error"] is None
        Server.slow = False
        api.post(f"/models/{mid}/install")
        assert wait_download(api, mid)["installed"]
        assert Server.asked[0] == 0 and Server.asked[1] > 0  # the second request asked only for the rest
        assert api.post(f"/models/{mid}/verify").status_code == 200 and model_state(api, mid)["verified"]
        file = api.app.state.models.path(mid)
        damaged = bytearray(file.read_bytes())
        damaged[5000] ^= 1
        file.write_bytes(damaged)
        r = api.post(f"/models/{mid}/verify")
        assert r.status_code == 409 and "damaged" in r.json()["detail"] and not model_state(api, mid)["installed"]
        assert api.post("/models/realesr-general-x4v3/verify").status_code == 200
    finally:
        server.shutdown()


# --- projects ---

def test_project_file_moves_between_devices(api, tmp_path):
    src = photo(tmp_path / "gambar é.png")
    pid, media = add_photo(api, src)
    run_photo(api, media, "photo_upscale", {"scale": 2})
    target = tmp_path / "p.restoreai.json"
    api.post(f"/projects/{pid}/export", json={"path": str(target)})
    first = api.get(f"/projects/{pid}").json()
    # The same project is not silently changed on this device.
    r = api.post("/projects/import", json={"path": str(target)})
    assert r.status_code == 409 and r.json()["code"] == "PROJECT_CONFLICT"
    copy = api.post("/projects/import", json={"path": str(target), "as_copy": True}).json()
    assert copy["uid"] != first["uid"] and copy["name"] == "Family (imported)" and copy["jobs"][0]["type"] == "photo_upscale"
    # On another device the photo lies next to the project file.
    away = tmp_path / "phone"
    away.mkdir()
    data = json.loads(target.read_text(encoding="utf-8"))
    data["media"][0]["path"] = "/data/user/0/app/gambar é.png"
    data["written_by"] = "android"
    data["jobs"][0]["location"] = "LOCAL_ANDROID"
    (away / "p.json").write_text(json.dumps(data), encoding="utf-8")
    src.rename(away / src.name)
    with client(tmp_path / "other") as other:
        got = other.post("/projects/import", json={"path": str(away / "p.json")}).json()
        assert got["uid"] == first["uid"] and not got["media"][0]["missing"]
        assert got["media"][0]["path"] == str(away / src.name)
        assert got["jobs"][0]["location"] == "LOCAL_ANDROID" and got["jobs"][0]["media_id"] == got["media"][0]["id"]
        assert other.delete(f"/media/{got['media'][0]['id']}").status_code == 204 and (away / src.name).exists()


@pytest.mark.parametrize("change", [{"format": "x"}, {"media": [{"name": "a"}]}, {"format_version": 99}, {"project": {}}])
def test_bad_project_files_are_refused(api, tmp_path, change):
    pid = api.post("/projects", json={"name": "x"}).json()["id"]
    good = json.loads(portable.dump(api.app.state.db, api.app.state.db.one("SELECT * FROM projects WHERE id=?", pid)))
    bad = tmp_path / "bad.json"
    bad.write_text(json.dumps({**good, **change}))
    r = api.post("/projects/import", json={"path": str(bad), "as_copy": True})
    assert r.status_code == 400 and r.json()["code"] == "PROJECT_INVALID"
    assert len(api.get("/projects").json()) == 1


def test_the_published_schema_is_current():
    path = Path(__file__).resolve().parents[1] / "database" / "schemas" / "project.schema.json"
    assert json.loads(path.read_text(encoding="utf-8")) == portable.ProjectFile.model_json_schema()


def test_damaged_database_is_replaced_by_the_backup(tmp_path):
    folder = tmp_path / "data"
    with client(folder) as c:
        c.post("/projects", json={"name": "Before"})
    for old in (folder / "backups").glob("*.db"):
        old.unlink()
    with client(folder):  # makes the backup that has the project
        pass
    for p in folder.glob("restoreai.db-*"):
        p.unlink()
    (folder / "restoreai.db").write_bytes(b"this is not a database" * 500)
    with client(folder) as c:
        assert "backup" in c.get("/health").json()["notice"]
        assert [p["name"] for p in c.get("/projects").json()] == ["Before"]
    assert list(folder.glob("restoreai-damaged-*.db"))


def test_a_project_of_the_android_app_can_be_opened(api):
    path = Path(__file__).parent / "data" / "android_project.json"
    r = api.post("/projects/import", json={"path": str(path)})
    assert r.status_code == 201, r.text
    m = api.get(f"/projects/{r.json()['id']}").json()["media"][0]
    assert m["missing"] and m["kind"] == "video" and m["path"].startswith("/data/user/0/app/")


def test_the_example_for_the_android_app_is_valid():
    path = Path(__file__).parent / "data" / "windows_project.json"
    assert portable.ProjectFile.model_validate_json(path.read_bytes()).jobs[0].location == "LOCAL_WINDOWS"


def test_every_part_has_the_same_version():
    import importlib.util
    spec = importlib.util.spec_from_file_location("version", Path(__file__).parents[1] / "scripts" / "version.py")
    version = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(version)
    assert version.problems() == []
