"""Runs the finished engine on real photos, films and recordings, and measures the results.

  python tests/acceptance.py REPORT_FOLDER [--samples FOLDER] [--models FOLDER] [--install MODELS] [--long MINUTES] [--only photo,video,audio]

The samples are public files of other projects. They are downloaded with a checksum and are not part of this repository.
Models that are not bundled are only used when they are in the --models folder, or named in --install to download them. The report has the numbers, and
pictures with the original on the left, so that a person can judge what numbers cannot.
"""
import argparse
import hashlib
import json
import os
import platform
import shutil
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

import cv2
import numpy as np
import psutil
from PIL import Image

sys.path[:0] = [str(Path(__file__).parents[1]), str(Path(__file__).parent)]
from ai_engine.image import repair  # noqa: E402
from ai_engine.video import media as video  # noqa: E402
from tests.cracks import crack, score  # noqa: E402
from tests.test_backend import client, wait, wait_download  # noqa: E402

OLD, FILM = "microsoft/Bringing-Old-Photos-Back-to-Life/master/test_images/", "pytorch/vision/main/test/assets/videos/"
SPEECH = "Rikorose/DeepFilterNet/main/assets/"
SAMPLES = {
    "scratch_a.png": (OLD + "old_w_scratch/a.png", "e3bcb96561e256b9510adf444915b84e2ad9d8a8ed186fa4f2cdf61a95d5f20a"),
    "scratch_b.png": (OLD + "old_w_scratch/b.png", "b6a11ecffc1387a9649cb50b1ab35ea045ad02e4cc4f417275e0ee51921aca01"),
    "scratch_d.png": (OLD + "old_w_scratch/d.png", "27cec4dc7567c3da29c6e061319d6c8c18f200e888d16298ddd5fec3ac023f7d"),
    "faded.png": (OLD + "old/b.png", "1e0afad5a93f95f26b424f95c1aa6664ab8a2e3b5e2aee4b7eef5847764958e9"),
    "river.jpg": ("piddnad/DDColor/master/assets/test_images/New%20York%20Riverfront%20December%2015,%201931.jpg",
                  "c114c9f0287d1abbbf8fa55953cd15c396a20ecf7267db7853a8c9a01dfef845"),
    "faces.png": ("xinntao/Real-ESRGAN/master/inputs/00017_gray.png", "e6ce7b360be12daa10aa0433eef4b3be095a54b3faaea23e95821065e9167b6b"),
    "soccer.avi": (FILM + "v_SoccerJuggling_g23_c01.avi", "e1d577a0b1590e3885d1117950a90adfe4849f222eafcc3aea73683e602dc26a"),
    "talk.mp4": (FILM + "SOX5yA1l24A.mp4", "d2dc17d708b367ddec88e7cbf8d432a2aab47c886df931db21b27fba90e1926f"),
    "street.avi": ("opencv/opencv/4.x/samples/data/vtest.avi", "45cddc9490be69345cbdab64ca583be65987e864ca408038e648db99e10516cf"),
    "noisy.wav": (SPEECH + "noisy_snr0.wav", "e1e08601f3b7ceb2f36d45c86343e38cd8927a73d7ad5526d6c4687c33aa7186"),
    "clean.wav": (SPEECH + "clean_freesound_33711.wav", "2d885e9f45c0f9381aee09a397ecd160aff1875ffb75ebe2217d21c3511b0d5d"),
}
MODELS = {"lama-opencv": "scratches", "ddcolor-tiny-fp16": "colour", "gfpgan-1.4": "faces"}


def fetch(folder):
    folder.mkdir(parents=True, exist_ok=True)
    for name, (url, checksum) in SAMPLES.items():
        path = folder / name
        if not path.exists():
            for attempt in range(4):
                try:
                    data = urllib.request.urlopen("https://raw.githubusercontent.com/" + url, timeout=60).read()
                    break
                except OSError:
                    if attempt == 3:
                        raise
                    time.sleep(2 ** attempt)
            assert hashlib.sha256(data).hexdigest() == checksum, f"{name} is not the expected file"
            path.write_bytes(data)


def rgb(path):
    return np.asarray(Image.open(path).convert("RGB"))


def psnr(a, b):
    return 10 * np.log10(255**2 / max(1e-9, ((a.astype(float) - b) ** 2).mean()))


def ssim(a, b):
    a, b = (cv2.cvtColor(x, cv2.COLOR_RGB2GRAY).astype(float) for x in (a, b))
    def mean(x): return cv2.GaussianBlur(x, (11, 11), 1.5)
    ma, mb = mean(a), mean(b)
    va, vb, both = mean(a * a) - ma**2, mean(b * b) - mb**2, mean(a * b) - ma * mb
    return float((((2 * ma * mb + 6.5) * (2 * both + 58.5)) / ((ma**2 + mb**2 + 6.5) * (va + vb + 58.5))).mean())


def clean_db(reference, x):
    """How far the wanted sound is above everything else, whatever the loudness (SI-SDR)."""
    n = min(len(reference), len(x))
    r, x = reference[:n] - reference[:n].mean(), x[:n] - x[:n].mean()
    wanted = r * (x @ r) / (r @ r)
    return 10 * np.log10((wanted @ wanted) / ((x - wanted) @ (x - wanted)))


def wave(path, rate=48000):
    import subprocess
    raw = subprocess.run([video.ffmpeg(), "-v", "error", "-i", str(path), "-ac", "1", "-ar", str(rate), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32).astype(float)


def shift_ms(a, b, rate=8000):
    """How much later b is than a, from the best match of both."""
    n = min(len(a), len(b))
    match = np.fft.irfft(np.fft.rfft(b[:n], 2 * n) * np.fft.rfft(a[:n], 2 * n).conj())
    at = int(np.argmax(np.abs(match)))
    return (at - 2 * n if at > n else at) * 1000 / rate


def frames(path, start=0, count=10**9):
    return video.read(path, video.probe(path), start, count)


def flicker(path, count=120):
    """Mean change of a pixel from frame to frame where nothing moves (the calmest half of the picture)."""
    total, before = [], None
    for f in frames(path, 0, count):
        g = cv2.resize(cv2.cvtColor(f, cv2.COLOR_RGB2GRAY), (320, 240), interpolation=cv2.INTER_AREA).astype(float)
        if before is not None:
            d = np.abs(g - before)
            total.append(np.sort(d.ravel())[: d.size // 2].mean())
        before = g
    return float(np.mean(total))


class Load(threading.Thread):
    """Processor and memory of the whole engine, its work processes included, while a job runs."""

    def __init__(self):
        super().__init__(daemon=True)
        self.cpu, self.peak, self.on = [], 0, True
        self.start()

    def run(self):
        me = psutil.Process()
        while self.on:
            self.cpu.append(psutil.cpu_percent(0.2))
            total = 0
            for p in [me, *me.children(recursive=True)]:
                try:
                    total += p.memory_info().rss
                except psutil.Error:
                    pass
            self.peak = max(self.peak, total)

    def stop(self):
        self.on = False
        self.join()
        return round(float(np.mean(self.cpu or [0]))), round(self.peak / 1024**2)


class Run:
    def __init__(self, out, samples, models):
        self.out, self.samples, self.rows = out, samples, []
        self.data = Path(tempfile.mkdtemp(prefix="acceptance-")) / "data"
        (self.data / "models").mkdir(parents=True)
        for m in MODELS:
            if models and (models / f"{m}.onnx").exists():
                shutil.copy(models / f"{m}.onnx", self.data / "models")
        self.api = client(self.data)
        self.api.__enter__()
        self.pid = self.api.post("/projects", json={"name": "Acceptance"}).json()["id"]

    def has(self, model):
        return next(m for m in self.api.get("/models").json() if m["id"] == model)["installed"]

    def install(self, model):
        for _ in range(4):  # the download goes on where it stopped
            self.api.post(f"/models/{model}/install")
            if wait_download(self.api, model)["installed"]:
                return
        raise SystemExit(f"{model} could not be downloaded")

    def add(self, path):
        path = Path(path)
        r = self.api.post(f"/projects/{self.pid}/media", json={"path": str(path)})
        assert r.status_code == 201, r.text
        for job in [j for j in self.api.get("/jobs").json() if j["media_id"] == r.json()["id"]]:
            wait(self.api, job["id"], "done", "failed", seconds=900)
        return r.json()["id"]

    def work(self, route, body, seconds=3600):
        load = Load()
        r = self.api.post(route, json=body)
        assert r.status_code == 201, r.text
        job = wait(self.api, r.json()["id"], "done", "failed", seconds=seconds)
        cpu, ram = load.stop()
        assert job["status"] == "done", job
        self.last = {"seconds": job["stats"]["seconds"], "ram_mb": job["stats"]["peak_ram_mb"], "all_ram_mb": ram, "cpu": cpu}
        return Path(job["output_path"])

    def photo(self, path, kind, params):
        return self.work("/jobs", {"media_id": self.add(path), "type": kind, "params": params})

    def note(self, area, name, ok, result):
        row = {"area": area, "name": name, "ok": bool(ok), "result": result, **self.last}
        self.rows.append(row)
        print("PASS" if ok else "FAIL", area, "|", name, "|", result, "|", json.dumps(self.last), flush=True)

    def pair(self, name, *pictures):
        h = max(p.shape[0] for p in pictures)
        same = [cv2.resize(p, (round(p.shape[1] * h / p.shape[0]), h), interpolation=cv2.INTER_CUBIC) for p in pictures]
        Image.fromarray(np.hstack(same)).save(self.out / f"{name}.jpg", quality=92)

    def temp(self, name):
        return self.data.parent / name


def photos(t):
    src = t.samples
    # Cracks drawn on photos without damage, so the truth is known.
    results = []
    for seed, name in enumerate(("river.jpg", "faces.png")):
        broken, truth = crack(rgb(src / name), seed)
        found = repair.find_damage(broken) > 0
        shown = broken.copy()
        shown[found] = (255, 30, 30)
        t.pair(f"cracks_{seed}", broken, shown)
        results.append(score(found, truth))
    part, right = np.mean(results, 0)
    t.last = {}  # no job yet
    t.note("Photo", "Cracks found by itself", part > 0.7 and right > 0.6, f"{part:.0%} of the drawn cracks found; {right:.0%} of the marks are right")
    if t.has("lama-opencv"):
        for name in ("scratch_a", "scratch_b", "scratch_d"):
            a = rgb(src / f"{name}.png")
            b = rgb(t.photo(src / f"{name}.png", "photo_repair", {"auto": True, "sensitivity": 0.5}))
            marked = repair.find_damage(a, 0.5) > 0
            changed = (a != b).any(2)
            near = cv2.dilate(marked.astype(np.uint8), np.ones((41, 41))) > 0
            t.pair(name, a, b)
            t.note("Photo", f"Old photo with scratches ({name[-1]})", changed.any() and not (changed & ~near).any(),
                   f"{marked.mean():.1%} of the photo was marked as damage by itself; {changed.mean():.1%} changed, all of it at the marks. "
                   "The picture shows what was missed")
        # Damage painted on a real photo, so the truth is known.
        truth, broken = rgb(src / "river.jpg"), rgb(src / "river.jpg").copy()
        lines = [((40, 60), (930, 210)), ((300, 20), (420, 660)), ((700, 90), (610, 670))]
        for p, q in lines:
            cv2.line(broken, p, q, (245, 240, 230), 5)
        Image.fromarray(broken).save(t.temp("broken.png"))
        out = rgb(t.photo(t.temp("broken.png"), "photo_repair", {"strokes": [{"points": [*p, *q], "width": 11} for p, q in lines]}))
        where = (broken != truth).any(2)
        simple = cv2.inpaint(broken, where.astype(np.uint8) * 255, 3, cv2.INPAINT_TELEA)
        x, y, z = (psnr(i[where], truth[where]) for i in (broken, simple, out))
        t.pair("repair_known", truth, broken, out)
        t.note("Photo", "Repair against the undamaged photo", z > x + 8 and z > y - 1, f"PSNR in the damage {x:.1f} → {z:.1f} dB (simple filling {y:.1f} dB)")
    truth = rgb(src / "river.jpg")
    h, w = truth.shape[0] // 2 * 2, truth.shape[1] // 2 * 2
    truth = truth[:h, :w]
    Image.fromarray(cv2.resize(truth, (w // 2, h // 2), interpolation=cv2.INTER_AREA)).save(t.temp("small.jpg"), quality=60)
    small = rgb(t.temp("small.jpg"))
    out, plain = rgb(t.photo(t.temp("small.jpg"), "photo_upscale", {"scale": 2})), cv2.resize(small, (w, h), interpolation=cv2.INTER_CUBIC)
    def fine(x): return cv2.Laplacian(cv2.cvtColor(x, cv2.COLOR_RGB2GRAY), cv2.CV_64F).std()
    t.pair("upscale_known", truth[200:500, 400:800], plain[200:500, 400:800], out[200:500, 400:800])
    t.note("Photo", "Small, compressed photo made 2x larger", fine(out) > fine(plain) * 1.2 and ssim(truth, out) > ssim(truth, plain) - 0.05,
           f"edges {fine(plain):.1f} → {fine(out):.1f} (original {fine(truth):.1f}); likeness to the original (SSIM) {ssim(truth, out):.3f}, plain enlarging {ssim(truth, plain):.3f}")
    a = rgb(src / "faded.png")
    b = rgb(t.photo(src / "faded.png", "photo_edit", {"auto_white_balance": True, "exposure": 0.4}))
    def cast(x): return float(np.ptp(x.reshape(-1, 3).mean(0)))
    t.pair("faded", a, b)
    t.note("Photo", "Faded colours balanced", cast(b) < cast(a) and b.shape == a.shape, f"colour cast {cast(a):.1f} → {cast(b):.1f}")
    if t.has("ddcolor-tiny-fp16"):
        for name in ("river.jpg", "faces.png"):
            a = rgb(src / name)
            b = rgb(t.photo(src / name, "photo_colorize", {}))
            la, lb = (cv2.cvtColor(x, cv2.COLOR_RGB2LAB).astype(float) for x in (a, b))
            colour, light = np.abs(lb[..., 1:] - 128).mean(), np.abs(la[..., 0] - lb[..., 0]).mean()
            t.pair(f"colour_{name[:-4]}", a, b)
            t.note("Photo", f"Black and white photo coloured ({name[:-4]})", colour > 3 and light < 3, f"mean colour {colour:.1f}; light changed by {light:.2f} of 255")
    if t.has("gfpgan-1.4"):
        a = rgb(src / "faces.png")
        mid = t.add(src / "faces.png")
        found = t.api.get(f"/media/{mid}/faces").json()
        b = rgb(t.work("/jobs", {"media_id": mid, "type": "photo_face", "params": {}}))
        x, y, w, h = (int(v) for v in found[0]["box"])
        s = np.s_[max(0, y):y + h, max(0, x):x + w]
        t.pair("faces", a, b)
        t.note("Photo", "Faces of a real photo", len(found) == 2 and fine(b[s]) > fine(a[s]) and ssim(a[s], b[s]) > 0.75,
               f"{len(found)} faces; edges {fine(a[s]):.1f} → {fine(b[s]):.1f}; likeness to the old face (SSIM) {ssim(a[s], b[s]):.2f}")


def videos(t, long):
    src = t.samples

    def restore(mid, **body):
        return t.work(f"/media/{mid}/restore", body)

    def middle(path):
        info = video.probe(path)
        return next(video.read(path, info, info["frames"] // 2, 1))

    path = src / "soccer.avi"
    out = restore(t.add(path), settings={"denoise": 1, "deblock": True, "deflicker": True, "sharpen": 0.3}, height=480)
    a, b = video.probe(path), video.probe(out)
    x, y = flicker(path), flicker(out)
    t.pair("video_low", middle(path), middle(out))
    t.note("Video", "Low resolution film with noise, to 480 lines", y < x and b["height"] == 480 and video.count_frames(out) == video.count_frames(path),
           f"{a['width']}×{a['height']} → {b['width']}×{b['height']}, {b['frames']} frames at {float(eval_rate(b)):.2f}/s kept; flicker of still areas {x:.2f} → {y:.2f}")
    path = src / "talk.mp4"
    out = restore(t.add(path), settings={"denoise": 1}, export={"audio": "restore", "codec": "h265"}, sound={"noise": "speech"})
    a, b = video.probe(path), video.probe(out)
    late = shift_ms(wave(path, 8000), wave(out, 8000))
    t.note("Video", "Film with sound: picture and sound stay together", abs(late) < 25 and abs(a["duration"] - b["duration"]) < 0.1 and a["fps"] == b["fps"],
           f"sound moved by {late:.1f} ms; length {a['duration']:.2f} → {b['duration']:.2f} s; {b['codec'] if 'codec' in b else 'h265'}")
    # Three real films in one: the cuts are known.
    joined = t.temp("scenes.mp4")
    same = "scale=320:240,setsar=1,fps=25,format=yuv420p"
    video.run_ffmpeg(["-i", src / "soccer.avi", "-t", "8", "-i", src / "talk.mp4", "-t", "8", "-i", src / "street.avi", "-filter_complex",
                      f"[0:v]{same}[a];[1:v]{same}[b];[2:v]{same}[c];[a][b][c]concat=n=3:v=1:a=0", "-crf", "16", joined])
    mid = t.add(joined)
    n, found = video.probe(joined)["frames"], [s["start"] for s in t.api.get(f"/media/{mid}/video").json()["scenes"]][1:]
    first = video.probe(src / "soccer.avi")
    wanted = [round(first["duration"] * 25), round((first["duration"] + 8) * 25)]
    out = restore(mid, settings={"fade": 0.5}, fps_factor=2)
    t.note("Video", "Several scenes, and twice the frame rate", all(any(abs(f - w) <= 2 for f in found) for w in wanted) and abs(video.count_frames(out) - 2 * n) <= 2,
           f"cuts at {wanted}, found {found}; {n} → {video.count_frames(out)} frames")
    path = src / "street.avi"
    out = restore(t.add(path), settings={"denoise": 1, "sharpen": 0.3})
    t.pair("video_street", middle(path), middle(out))
    t.note("Video", "80 seconds, 768×576, 10 frames/s", video.count_frames(out) == video.count_frames(path), f"{video.count_frames(out)} frames, all of them")
    if t.has("ddcolor-tiny-fp16"):
        gray = t.temp("gray.mp4")
        video.run_ffmpeg(["-i", src / "soccer.avi", "-t", "3", "-vf", "hue=s=0", "-crf", "14", gray])
        out = restore(t.add(gray), settings={"colorize": 0.8})
        means = [cv2.cvtColor(f, cv2.COLOR_RGB2LAB)[..., 1:].astype(float).mean((0, 1)) - 128 for f in frames(out)]
        jumps = max(np.abs(p - q).max() for p, q in zip(means, means[1:]))
        t.pair("video_colour", middle(gray), middle(out), middle(src / "soccer.avi"))
        t.note("Video", "Black and white film coloured", jumps < 2, f"largest jump of the mean colour between frames {jumps:.2f} of 255")
    if long:
        path = t.temp("long.mp4")
        video.run_ffmpeg(["-stream_loop", str(int(long * 60 / 8)), "-i", src / "soccer.avi", "-t", str(long * 60), "-crf", "20", "-preset", "veryfast", path])
        size = path.stat().st_size / 1024**2
        mid = t.add(path)
        short = t.rows[-1]["ram_mb"]
        out = restore(mid, settings={"denoise": 1, "deflicker": True})
        t.note("Video", f"Long film ({long:g} minutes)", video.count_frames(out) == video.count_frames(path) and t.last["ram_mb"] < 1500,
               f"{video.count_frames(out)} frames, {size:.0f} MB; memory {t.last['ram_mb']} MB (the 80 second film or colouring: {short} MB)")


def eval_rate(info):
    from fractions import Fraction
    return Fraction(info["fps"])


def sounds(t):
    clean, noisy = wave(t.samples / "clean.wav"), wave(t.samples / "noisy.wav")

    def restored(path, **settings):
        return t.work(f"/media/{t.add(path)}/sound/restore", {"sound": settings})

    def write(name, x):
        import wave as files
        with files.open(str(t.temp(name)), "wb") as f:
            f.setparams((1, 2, 48000, 0, "NONE", ""))
            f.writeframes((x.clip(-1, 1) * 32767).astype("<i2").tobytes())
        return t.temp(name)

    for strength in (0.6, 1.0):
        x = wave(restored(t.samples / "noisy.wav", noise="speech", strength=strength, normalize=False))
        a, b = clean_db(clean, noisy), clean_db(clean, x)
        t.note("Audio", f"Voice in loud background noise, strength {strength:.0%}", b > a + 3 and len(x) == len(noisy),
               f"voice above the noise {a:.1f} → {b:.1f} dB; length kept; moved by {shift_ms(noisy[::6], x[::6]):.1f} ms")
    rng, n = np.random.default_rng(1), np.arange(len(clean)) / 48000
    hiss = np.convolve(rng.normal(0, 0.02, len(clean)), [1, -0.9], "same")
    hum = 0.03 * np.sin(2 * np.pi * 50 * n) + 0.015 * np.sin(2 * np.pi * 150 * n)
    for name, bad, settings in (("hiss", clean + hiss, {"noise": "off", "hiss": 0.7}), ("hum of 50 Hz", clean + hum, {"noise": "off", "hum": 50}),
                                ("hiss and hum, for music", clean + hiss + hum, {"noise": "gentle", "strength": 0.6, "hiss": 0.5, "hum": 50})):
        x = wave(restored(write("bad.wav", bad), normalize=False, **settings))
        a, b = clean_db(clean, bad), clean_db(clean, x)
        t.note("Audio", f"Real voice with added {name}", b > a + 1, f"voice above the fault {a:.1f} → {b:.1f} dB")
    x = wave(restored(t.samples / "clean.wav", noise="speech", strength=0.6, normalize=False))
    t.note("Audio", "A clean voice is not damaged", clean_db(clean, x) > 15, f"difference to the original {clean_db(clean, x):.1f} dB below the voice")
    for form in ("mp3", "m4a", "flac"):
        converted = t.temp(f"in.{form}")
        video.run_ffmpeg(["-i", t.samples / "noisy.wav", converted])
        out = restored(converted, format=form)
        x = wave(out)
        t.note("Audio", f"{form} in and out", out.suffix == f".{form}" and abs(len(x) / 48000 - len(noisy) / 48000) < 0.1 and np.abs(x).max() <= 1.0,
               f"{len(x) / 48000:.2f} of {len(noisy) / 48000:.2f} s; peak {20 * np.log10(np.abs(x).max()):.1f} dB")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("out", type=Path)
    p.add_argument("--samples", type=Path, default=Path(tempfile.gettempdir()) / "restoreai-samples")
    p.add_argument("--models", type=Path)
    p.add_argument("--install", default="", help="downloads these models the way the app does")
    p.add_argument("--long", type=float, default=0)
    p.add_argument("--only", default="photo,video,audio")
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    fetch(a.samples)
    originals = {f.name: hashlib.sha256(f.read_bytes()).hexdigest() for f in a.samples.iterdir()}
    t = Run(a.out, a.samples, a.models)
    try:
        for m in filter(None, a.install.split(",")):
            t.install(m)
        if "photo" in a.only:
            photos(t)
        if "video" in a.only:
            videos(t, a.long)
        if "audio" in a.only:
            sounds(t)
        system = t.api.get("/stats").json()
        t.last = {}
        t.note("All", "Temporary files", system["temp_used_gb"] == 0, f"{system['temp_used_gb']} GB left after the work")
        same = all(hashlib.sha256((a.samples / n).read_bytes()).hexdigest() == h for n, h in originals.items())
        t.note("All", "Original files", same, "unchanged" if same else "CHANGED")
    finally:
        t.api.__exit__(None, None, None)
        shutil.rmtree(t.data.parent, ignore_errors=True)
    cpu = platform.processor() or platform.machine()
    try:
        cpu = next(line.split(":")[1].strip() for line in open("/proc/cpuinfo") if line.startswith("model name"))
    except (OSError, StopIteration):
        pass
    head = {"system": platform.platform(), "cpu": cpu, "cores": os.cpu_count(), "ram_gb": round(psutil.virtual_memory().total / 1024**3)}
    (a.out / "results.json").write_text(json.dumps({"machine": head, "results": t.rows}, indent=1))
    print("MACHINE", json.dumps(head))
    bad = [r["name"] for r in t.rows if not r["ok"]]
    print(f"{len(t.rows) - len(bad)} of {len(t.rows)} passed", *bad, sep="\n")
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
