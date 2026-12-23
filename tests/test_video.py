"""Video tests. The clips are made by FFmpeg here; every frame carries its own number as a bar code."""
import subprocess
import sys
import time
from fractions import Fraction
from pathlib import Path

import cv2
import numpy as np
import pytest
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
from test_backend import add_photo, api, wait  # noqa: E402,F401
from ai_engine.video import media as video  # noqa: E402
from ai_engine.video import movie, scenes  # noqa: E402


def picture(n, w=320, h=240, scene=0):
    """Smooth background per scene, a moving square, and frame number n in 10 black or white blocks."""
    y, x = np.mgrid[0:h, 0:w]
    base = [(90, 60, 40), (30, 110, 60), (60, 60, 150), (150, 140, 60)][scene % 4]
    rgb = np.stack([c + x * 0.15 + y * 0.1 for c in base], 2).clip(0, 255).astype(np.uint8)
    rgb[100:140, 20 + (n * 3) % 200:60 + (n * 3) % 200] = (230, 200, 180)
    for b in range(10):
        rgb[h - 40:h - 10, 10 + b * 30:40 + b * 30] = 235 if n >> b & 1 else 20
    return rgb


def number(rgb):
    h, w = rgb.shape[:2]
    k = w / 320
    return sum((rgb[int(h - 25 * k), int((25 + b * 30) * k)].mean() > 128) << b for b in range(10))


def make(path, frames, rate="25", extra=(), sound=True, inputs=()):
    first = next(frames := iter(frames))
    h, w = first.shape[:2]
    cmd = [video.ffmpeg(), "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{w}x{h}", "-r", rate, "-i", "-",
           *(["-f", "lavfi", "-i", "sine=440:r=48000"] if sound else []), *inputs, "-c:v", "libx264", "-crf", "12",
           "-pix_fmt", "yuv420p", *(["-shortest", "-c:a", "aac"] if sound else []), *extra, str(path)]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    p.stdin.write(first.tobytes())
    for f in frames:
        p.stdin.write(f.tobytes())
    p.stdin.close()
    assert p.wait() == 0
    return path


def numbers(path):
    info = video.probe(path)
    return [number(f) for f in video.read(path, info, 0, info["frames"] + 50)]


@pytest.fixture(scope="module")
def clip(tmp_path_factory):
    """120 frames, cuts at 40 and 75."""
    path = tmp_path_factory.mktemp("clip") / "clip é.mp4"  # a name with a space and an accent
    return make(path, (picture(n, scene=(n >= 40) + (n >= 75)) for n in range(120)))


def add_video(c, path):
    pid = c.post("/projects", json={"name": "Film"}).json()["id"]
    r = c.post(f"/projects/{pid}/media", json={"path": str(path)})
    assert r.status_code == 201, r.text
    mid = r.json()["id"]
    job = next(j for j in c.get("/jobs").json() if j["media_id"] == mid)
    job = wait(c, job["id"], "done", "failed")
    assert job["status"] == "done", job
    return pid, mid


def restore(c, mid, **body):
    r = c.post(f"/media/{mid}/restore", json=body)
    assert r.status_code == 201, r.text
    job = wait(c, r.json()["id"], "done", "failed")
    assert job["status"] == "done", job
    return Path(job["output_path"])


@pytest.mark.parametrize("rate", ["25", "24000/1001", "15"])
def test_every_frame_is_found_by_its_number(tmp_path, rate):
    path = make(tmp_path / "a.mp4", (picture(n) for n in range(200)), rate)
    info = video.probe(path)
    assert Fraction(info["fps"]) == Fraction(rate) and info["frames"] == 200
    assert numbers(path) == list(range(200))
    for n in (0, 1, 77, 150, 199):
        assert [number(f) for f in video.read(path, info, n, 3)] == list(range(n, min(200, n + 3)))


def test_late_start_and_variable_rate_keep_time(tmp_path):
    # The picture starts 0.4 s after the sound, and every third frame is missing.
    path = make(tmp_path / "v.mkv", (picture(n) for n in range(90)), "25", ["-vf", "select=mod(n\\,3),setpts=PTS+0.4/TB", "-fps_mode", "vfr"])
    info = video.probe(path)
    got = [number(f) for f in video.read(path, info, 0, info["frames"])]
    offset = round(0.4 * float(Fraction(info["fps"])))
    step = 25 / float(Fraction(info["fps"]))
    assert all(abs(n - (i - offset) * step) <= 2 for i, n in enumerate(got) if i > offset and n < 85), got


def test_size_of_turned_and_wide_pixel_video(tmp_path):
    a = make(tmp_path / "a.mp4", (picture(n) for n in range(5)), extra=["-vf", "setsar=2/1"], sound=False)
    assert (video.probe(a)["width"], video.probe(a)["height"]) == (640, 240)
    b = tmp_path / "b.mp4"
    video.run_ffmpeg(["-display_rotation", "90", "-i", a, "-c", "copy", "-bsf:v", "h264_metadata=sample_aspect_ratio=1/1", b])
    info = video.probe(b)
    assert info["height"] > info["width"]
    assert next(video.read(b, info, 0, 1)).shape == (info["height"], info["width"], 3)


def test_cuts_but_no_flashes():
    change = np.full(100, 3.0)
    change[40] = 60
    change[70] = change[71] = 60  # flash: there and back
    assert scenes.find_cuts(change, 10) == [40]


def test_scenes_restore_and_sound(api, clip):  # noqa: F811
    before = clip.read_bytes()
    pid, mid = add_video(api, clip)
    d = api.get(f"/media/{mid}/video").json()
    assert [(s["start"], s["end"]) for s in d["scenes"]] == [(0, 40), (40, 75), (75, 120)]
    out = restore(api, mid, settings={"denoise": 1, "fade": 0.5, "sharpen": 0.3, "deflicker": True, "deblock": True})
    assert numbers(out) == list(range(120))
    a, b = video.probe(clip), video.probe(out)
    assert b["fps"] == a["fps"] and b["audio"] == "aac" and abs(a["duration"] - b["duration"]) < 0.06
    assert clip.read_bytes() == before
    second = restore(api, mid)
    assert second != out and out.exists()


def test_selected_scenes_settings_and_size(api, clip):  # noqa: F811
    _, mid = add_video(api, clip)
    s = api.get(f"/media/{mid}/video").json()["scenes"]
    api.put(f"/media/{mid}/scenes", json={"ids": [s[1]["id"]], "excluded": True})
    api.put(f"/media/{mid}/scenes", json={"ids": [s[2]["id"]], "settings": {"brightness": 0.5}})
    out = restore(api, mid, only_selected=True, height=480)
    info = video.probe(out)
    assert (info["width"], info["height"]) == (640, 480)
    assert numbers(out) == [*range(40), *range(75, 120)]
    assert abs(info["duration"] - 85 / 25) < 0.06 and info["audio"]
    whole = restore(api, mid)
    info = video.probe(whole)
    get = lambda n: next(video.read(whole, info, n, 1))[20:80].mean()  # noqa: E731
    want = lambda n, scene: picture(n, scene=scene)[20:80].mean()  # noqa: E731
    assert abs(get(10) - want(10, 0)) < 3 and abs(get(50) - want(50, 1)) < 3  # unchanged colours
    assert get(100) > want(100, 2) + 20
    api.put(f"/media/{mid}/scenes", json={"ids": [x["id"] for x in s], "excluded": True})
    assert api.post(f"/media/{mid}/restore", json={}).status_code == 409


def test_split_and_merge(api, clip):  # noqa: F811
    _, mid = add_video(api, clip)
    s = api.post(f"/media/{mid}/scenes/split", json={"frame": 20}).json()
    assert [x["start"] for x in s] == [0, 20, 40, 75]
    assert api.post(f"/media/{mid}/scenes/split", json={"frame": 20}).status_code == 409
    s = api.post(f"/media/{mid}/scenes/{s[0]['id']}/merge").json()
    assert [(x["start"], x["end"]) for x in s] == [(0, 40), (40, 75), (75, 120)]
    assert api.post(f"/media/{mid}/scenes/{s[-1]['id']}/merge").status_code == 409


def test_double_frame_rate(api, clip):  # noqa: F811
    _, mid = add_video(api, clip)
    out = restore(api, mid, fps_factor=2)
    info = video.probe(out)
    assert Fraction(info["fps"]) == 50 and info["frames"] == 240 and abs(info["duration"] - 4.8) < 0.06
    got = [f[120].astype(int) for f in video.read(out, info, 0, 240)]
    left = [int(np.argmax(r[:, 0] > 190)) for r in got[:78]]
    assert all(b - a in (1, 2) for a, b in zip(left[10:70], left[11:70])), left  # moves 1.5 px per frame now
    assert np.abs(got[79] - got[78]).max() < 8  # nothing is mixed across a cut


def test_pause_and_resume_make_the_same_video(api, clip, monkeypatch):  # noqa: F811
    _, mid = add_video(api, clip)
    settings = {"denoise": 2, "sharpen": 0.5, "stabilize": True}
    whole = restore(api, mid, settings=settings)
    jid = api.post(f"/media/{mid}/restore", json={"settings": settings}).json()["id"]
    folder = api.app.state.queue.store().path(jid)
    end = time.time() + 30
    while not list(folder.glob("part-*.mp4")) and time.time() < end:
        time.sleep(0.002)
    r = api.post(f"/jobs/{jid}/pause")
    assert r.status_code == 200, r.text
    assert wait(api, jid, "interrupted", "done")["status"] == "interrupted"
    first = folder / "part-00000.mp4"
    made = first.stat().st_mtime_ns
    assert api.post(f"/jobs/{jid}/resume").status_code == 200
    seen = []
    while (job := next(j for j in api.get("/jobs").json() if j["id"] == jid))["status"] != "done":
        assert job["status"] in ("queued", "running"), job
        if first.exists():
            seen.append(first.stat().st_mtime_ns)
        time.sleep(0.01)
    assert set(seen) == {made}  # the finished part was not made again
    info = video.probe(whole)
    for a, b in zip(video.read(whole, info, 0, 200), video.read(job["output_path"], info, 0, 200), strict=True):
        assert np.array_equal(a, b)
    assert not folder.exists()


def test_damaged_frames_are_rebuilt_and_replaced(api, tmp_path):  # noqa: F811
    def film(n):
        p = picture(n)
        return np.full_like(p, 250) if n in (30, 31) else p
    path = make(tmp_path / "flash.mp4", (film(n) for n in range(60)))
    pid, mid = add_video(api, path)
    r = api.put(f"/media/{mid}/frames", json={"start": 30, "end": 32})
    assert r.json()["fixed"] == [30, 31], r.text
    photo = api.post(f"/media/{mid}/frames/50/edit").json()
    assert photo["frame_of"] == mid and photo["frame_index"] == 50
    red = np.asarray(Image.open(photo["path"])).copy()
    red[:60] = (200, 0, 0)
    Image.fromarray(red).save(tmp_path / "red.png")
    assert api.put(f"/media/{mid}/frames", json={"start": 50, "end": 51, "path": str(tmp_path / "red.png")}).status_code == 200
    assert api.put(f"/media/{mid}/frames", json={"start": 0, "end": 30}).status_code == 422
    assert api.post(f"/media/{mid}/frames/50/edit").json()["path"] == str(tmp_path / "red.png")  # the repaired version
    thumbs = {t["frame"]: t for t in api.get(f"/media/{mid}/thumbs?frames=29,30,50").json()}
    assert thumbs[30]["fixed"] and not thumbs[29]["fixed"] and Path(thumbs[29]["path"]).exists()
    out = restore(api, mid)
    info = video.probe(out)
    f = list(video.read(out, info, 0, 60))
    assert len(f) == 60
    for n in (30, 31):
        good = picture(n)
        assert np.abs(f[n][:90].astype(int) - good[:90]).mean() < 4
        assert np.abs(f[n][95:145].astype(int) - good[95:145]).mean() < 6  # the square is where it should be
    # Measurements use the repaired frames, so the flash leaves no dark frame behind.
    calm = restore(api, mid, settings={"deflicker": True, "fade": 0.5})
    light = [x[60:90].mean() for x in video.read(calm, info, 20, 20)]
    assert max(light) - min(light) < 3, light
    assert f[50][20, 100, 0] > 170 and f[50][20, 100, 1] < 40 and f[51][20, 100, 0] < 150
    assert api.post(f"/media/{mid}/frames/reset", json={"start": 0, "end": 60}).json()["fixed"] == []


def test_edited_result_still_belongs_to_the_frame(api, clip):  # noqa: F811
    pid, mid = add_video(api, clip)
    photo = api.post(f"/media/{mid}/frames/10/edit").json()
    job = api.post("/jobs", json={"media_id": photo["id"], "type": "photo_tint", "params": {
        "strokes": [{"points": [10, 10], "width": 30, "color": "#c03020"}]}}).json()
    job = wait(api, job["id"], "done", "failed")
    again = api.post(f"/projects/{pid}/media", json={"path": job["output_path"]}).json()
    assert (again["frame_of"], again["frame_index"]) == (mid, 10)


def test_preview_shows_the_finished_look(api, clip):  # noqa: F811
    _, mid = add_video(api, clip)
    r = api.post(f"/media/{mid}/preview", json={"frame": 50, "settings": {"brightness": 0.5}})
    job = wait(api, r.json()["id"], "done", "failed")
    assert job["status"] == "done", job
    pic = np.asarray(Image.open(job["output_path"]))
    assert number(pic) == 50 and pic[20:80].mean() > picture(50, scene=1)[20:80].mean() + 20
    assert api.get(f"/media/{mid}/video").json()["seconds_per_frame"] > 0


def test_shaky_video_gets_steady():
    rng = np.random.default_rng(1)
    shake = rng.normal(0, 4, (60, 2))
    texture = cv2.GaussianBlur(rng.integers(0, 255, (400, 500, 3), np.uint8), (0, 0), 3)
    texture = cv2.normalize(texture, None, 0, 255, cv2.NORM_MINMAX)
    shaky = [cv2.warpAffine(texture, np.float32([[1, 0, x - 80], [0, 1, y - 80]]), (320, 240)) for x, y in shake]
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        path = make(Path(d) / "s.mp4", shaky, sound=False)
        info = video.probe(path)
        s = {"stabilize": True, "fade": 0, "deflicker": False}
        m = movie.measure(path, info, {"start": 0, "end": 60, "settings": s})
        steady = [movie.stabilized(f, m["fix"][i]) for i, f in enumerate(video.read(path, info, 0, 60))]

    def motion(frames):
        g = [cv2.cvtColor(f, cv2.COLOR_RGB2GRAY).astype(np.float32) for f in frames]
        return np.mean([np.hypot(*cv2.phaseCorrelate(a, b)[0]) for a, b in zip(g, g[1:])])
    assert motion(steady) < motion(shaky) * 0.35


def test_flicker_is_reduced(tmp_path):
    rng = np.random.default_rng(2)
    gain = rng.uniform(0.8, 1.2, 60)
    path = make(tmp_path / "f.mp4", ((picture(0) * g).clip(0, 255).astype(np.uint8) for g in gain), sound=False)
    info = video.probe(path)
    s = {"stabilize": False, "fade": 0, "deflicker": True, "brightness": 0, "contrast": 0, "warmth": 0}
    m = movie.measure(path, info, {"start": 0, "end": 60, "settings": s})
    frames = list(video.read(path, info, 0, 60))
    after = [cv2.LUT(f, movie.tone(s, m, i)).mean() for i, f in enumerate(frames)]
    assert np.std(after) < np.std([f.mean() for f in frames]) * 0.35


def test_broken_and_unknown_files(api, tmp_path, clip):  # noqa: F811
    pid = api.post("/projects", json={"name": "x"}).json()["id"]
    (tmp_path / "a.mp4").write_text("not a video")
    assert api.post(f"/projects/{pid}/media", json={"path": str(tmp_path / "a.mp4")}).status_code == 415
    # A cut-off transport stream still opens; what is there is restored.
    whole = tmp_path / "w.ts"
    video.run_ffmpeg(["-i", clip, "-c", "copy", whole])
    (tmp_path / "half.ts").write_bytes(whole.read_bytes()[:whole.stat().st_size // 2])
    _, mid = add_video(api, tmp_path / "half.ts")
    frames = api.get(f"/media/{mid}/video").json()["info"]["frames"]
    assert 20 < frames < 120
    assert len(numbers(restore(api, mid))) == frames


def test_ai_on_video(api, tmp_path):  # noqa: F811
    small = (cv2.resize(picture(n), (96, 72), interpolation=cv2.INTER_AREA) for n in [*range(6), *([6] * 6)])
    _, mid = add_video(api, make(tmp_path / "s.mp4", small))
    out = restore(api, mid, settings={"enhance": True}, height=144)
    info = video.probe(out)
    assert (info["width"], info["height"], video.count_frames(out)) == (192, 144, 12)


@pytest.mark.skipif("RESTOREAI_TEST_DOWNLOADS" not in __import__("os").environ, reason="downloads 135 MB")
def test_real_color_on_video(api, tmp_path):  # noqa: F811
    api.post("/models/ddcolor-tiny-fp16/install")
    end = time.time() + 200
    while next(m for m in api.get("/models").json() if m["id"] == "ddcolor-tiny-fp16")["progress"] is not None and time.time() < end:
        time.sleep(0.2)
    data = pytest.importorskip("skimage.data")
    face = cv2.resize(data.astronaut(), (320, 320), interpolation=cv2.INTER_AREA)
    gray = np.repeat(cv2.cvtColor(face, cv2.COLOR_RGB2GRAY)[..., None], 3, 2)
    noise = np.random.default_rng(0)
    film = (np.roll(gray, n, 1).clip(0, 255) + noise.normal(0, 4, gray.shape) for n in range(70))
    _, mid = add_video(api, make(tmp_path / "bw.mp4", (f.clip(0, 255).astype(np.uint8) for f in film)))
    out = restore(api, mid, settings={"colorize": 0.8})
    info = video.probe(out)
    lab = [cv2.cvtColor(f, cv2.COLOR_RGB2LAB)[..., 1:].astype(float) - 128 for f in video.read(out, info, 0, 70)]
    assert len(lab) == 70 and np.abs(lab[30]).mean() > 3  # there is colour
    # The mean colour does not jump, also not between two parts (frame 60).
    jumps = [np.abs(a.mean((0, 1)) - b.mean((0, 1))).max() for a, b in zip(lab, lab[1:])]
    assert max(jumps) < 1.5, jumps


def test_projects_of_the_version_without_video_are_kept(tmp_path):
    import sqlite3
    from windows_engine.storage import db as db_mod
    con = sqlite3.connect(tmp_path / "old.db")
    con.executescript(db_mod.VERSIONS[0] + "PRAGMA user_version=1;"
                      "INSERT INTO projects VALUES (1,'Family','','2026','2026');"
                      "INSERT INTO media_files VALUES (1,1,'a.png','photo',5,10,10,'2026');")
    con.close()
    for _ in range(2):  # also when opened again
        db = db_mod.Database(tmp_path / "old.db")
        assert db.one("SELECT name FROM projects")["name"] == "Family"
        assert db.one("SELECT * FROM media_files")["frame_of"] is None
        db.close()
