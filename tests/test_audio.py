"""Sound tests. Every recording is made here, so the right answer is known."""
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).parent))
from test_backend import add_photo, api, wait  # noqa: E402,F401
from test_video import make, numbers, picture  # noqa: E402
from ai_engine.audio import media as audio  # noqa: E402
from ai_engine.audio import restore, speech  # noqa: E402
from ai_engine.audio.spectrum import BINS, HOP, RATE, Analysis, Synthesis  # noqa: E402
from ai_engine.video import media as video  # noqa: E402

OFF = {"noise": "off", "normalize": False}


def write(path, x, rate=RATE):
    x = np.atleast_2d(x)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(len(x))
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes((x.T.clip(-1, 1) * 32767).astype("<i2").tobytes())
    return path


def load(path, channels=1):
    return np.concatenate(list(audio.read(path, channels)), 1)


def melody(seconds=6):
    """Notes with pauses between them."""
    t = np.arange(int(seconds * RATE)) / RATE
    note = np.array([330, 440, 523, 392])[(t * 2).astype(int) % 4]
    on = np.clip(np.sin(2 * np.pi * t * 2) * 4, 0, 1)
    return 0.2 * on * (np.sin(2 * np.pi * note * t) + 0.4 * np.sin(4 * np.pi * note * t))


def error_db(clean, x):
    """How far x is below or above the clean signal; more is better."""
    x = np.ravel(x)[:len(clean)]
    k = (clean @ x) / (clean @ clean)
    return 10 * np.log10(((k * clean) ** 2).sum() / ((x - k * clean) ** 2).sum())


def restored(api, path, name="A", **sound):
    pid, media = add_photo(api, path, name)
    r = api.post(f"/media/{media['id']}/sound/restore", json={"sound": sound})
    assert r.status_code == 201, r.text
    job = wait(api, r.json()["id"], "done", "failed")
    assert job["status"] == "done", job["error"]
    return Path(job["output_path"]), job


def test_spectrum_gives_back_the_same_sound():
    x = np.random.default_rng(1).normal(size=(2, HOP * 50)).astype(np.float32)
    a, b = Analysis(2), Synthesis(2)
    y = np.concatenate([b(a(x[:, :HOP * 7])), b(a(x[:, HOP * 7:]))], 1)
    assert np.abs(y[:, HOP:] - x[:, :-HOP]).max() < 1e-5


def test_bands_cover_every_frequency():
    assert speech.WIDTHS.sum() == BINS and speech.WIDTHS.min() >= 2 and len(speech.WIDTHS) == 32


def test_nothing_changes_without_settings(api, tmp_path):
    x = np.stack([melody(), melody()[::-1] * 0.5])
    src = write(tmp_path / "pita lama é.wav", x)
    before = src.read_bytes()
    out, job = restored(api, src, **OFF)
    y = load(out, 2)
    assert y.shape == x.shape and np.abs(y - x).max() < 2e-4  # not even shifted by one sample
    assert src.read_bytes() == before and out.name == "pita lama é_restored.wav"
    assert job["provider"] == "CPUExecutionProvider"


@pytest.mark.parametrize("fault,settings,better", [
    ("noise", {"noise": "gentle"}, 5), ("hiss", {"hiss": 1.0}, 6), ("hum", {"hum": 50}, 8), ("clicks", {"clicks": True}, 5)])
def test_faults_get_weaker(api, tmp_path, fault, settings, better):
    c, r = melody(), np.random.default_rng(2)
    t = np.arange(len(c)) / RATE
    bad = {"noise": r.normal(size=len(c)) * 0.02, "hiss": np.diff(r.normal(size=len(c) + 1)) * 0.02,
           "hum": 0.05 * sum(np.sin(2 * np.pi * 50 * k * t + k) / k for k in range(1, 6)), "clicks": np.zeros(len(c))}[fault]
    if fault == "clicks":
        at = r.integers(500, len(c) - 500, 60)
        bad[at] = 0.7
        bad[at + 1] = -0.4
    src = write(tmp_path / "a.wav", c + bad)
    pid, media = add_photo(api, src)
    facts = api.get(f"/media/{media['id']}/sound").json()
    assert facts["hum"] == (50 if fault == "hum" else None)
    r = api.post(f"/media/{media['id']}/sound/restore", json={"sound": {**OFF, **settings}})
    job = wait(api, r.json()["id"], "done", "failed")
    assert job["status"] == "done", job["error"]
    assert error_db(c, load(job["output_path"])) > error_db(c, c + bad) + better


def test_speech_model_removes_noise_and_keeps_the_length(api, tmp_path):
    n = int(25.123 * RATE)  # more than two chunks and not a whole number of frames
    x = np.random.default_rng(3).normal(size=n) * 0.03
    out, job = restored(api, write(tmp_path / "n.wav", x), noise="speech", strength=1.0, normalize=False)
    y = load(out)
    assert y.shape[1] == n
    assert np.sqrt((y[0, RATE:] ** 2).mean()) < 0.03 * 0.1, "noise without a voice goes away"
    kept, _ = restored(api, write(tmp_path / "k.wav", x), "B", noise="speech", strength=0.0, normalize=False)
    assert np.abs(load(kept)[0] - x).max() < 2e-4
    assert job["stats"]["peak_ram_mb"] < 700


def test_loudness_volume_and_no_clipping(api, tmp_path):
    src = write(tmp_path / "quiet.wav", melody() * 0.05)
    out, _ = restored(api, src, noise="off", normalize=True)
    facts = audio.overview(out, audio.probe(out))
    assert abs(facts["lufs"] - restore.TARGET) < 1
    loud, _ = restored(api, src, "B", noise="off", normalize=True, volume=20)
    assert np.abs(load(loud)).max() <= 0.93
    silent, _ = restored(api, write(tmp_path / "silent.wav", np.zeros(RATE * 2)), "C", noise="speech", normalize=True)
    assert np.abs(load(silent)).max() < 1e-3


@pytest.mark.parametrize("form,codec", [("wav", "pcm_s24le"), ("flac", "flac"), ("mp3", "mp3"), ("m4a", "aac")])
def test_formats_in_and_out(api, tmp_path, form, codec):
    c = melody(4)
    src = tmp_path / f"in.{form}"
    subprocess.run([video.ffmpeg(), "-v", "error", "-y", "-i", str(write(tmp_path / "x.wav", c)), "-ar", "44100",
                    "-metadata", "title=Nenek", str(src)], check=True)
    out, _ = restored(api, src, **OFF, format=form)
    info = audio.probe(out)
    assert (info["audio"], info["sample_rate"], info["channels"]) == (codec, 44100, 1)
    assert abs(info["seconds"] - 4) < 0.1 and error_db(c, load(out)) > 20
    if form != "wav":
        text = subprocess.run([video.ffmpeg(), "-i", str(out)], capture_output=True, text=True).stderr
        assert "Nenek" in text


def test_preview_is_a_piece_of_the_result(api, tmp_path):
    c = melody(40) + np.random.default_rng(4).normal(size=40 * RATE) * 0.01
    pid, media = add_photo(api, write(tmp_path / "a.wav", c))
    api.get(f"/media/{media['id']}/sound")
    body = {"sound": {"noise": "gentle", "normalize": True}, "start": 20}
    j = api.post(f"/media/{media['id']}/sound/preview", json=body).json()
    job = wait(api, j["id"], "done", "failed")
    assert job["status"] == "done", job["error"]
    before, after = load(job["stats"]["before"])[0], load(job["output_path"])[0]
    assert len(before) == len(after) == restore.PREVIEW * RATE
    assert np.abs(before - c[20 * RATE:35 * RATE]).max() < 2e-4
    r = api.post(f"/media/{media['id']}/sound/restore", json=body).json()
    whole = load(wait(api, r["id"], "done", "failed")["output_path"])[0][20 * RATE:35 * RATE]
    a, b = after[RATE:], whole[RATE:]
    assert 10 * np.log10((b**2).sum() / ((a - b) ** 2).sum()) > 15 and abs(20 * np.log10(a.std() / b.std())) < 1
    assert len(api.get(f"/jobs/{r['id']}/waveform").json()["peaks"]) >= 1000
    api.delete(f"/media/{media['id']}")
    assert not Path(job["output_path"]).exists() and (tmp_path / "a.wav").exists()


def test_wrong_input_is_refused(api, tmp_path):
    text = tmp_path / "a.mp3"
    text.write_text("this is not sound")
    pid = api.post("/projects", json={"name": "x"}).json()["id"]
    assert api.post(f"/projects/{pid}/media", json={"path": str(text)}).status_code == 415
    mute = make(tmp_path / "mute.mp4", (picture(n) for n in range(10)), sound=False)
    r = api.post(f"/projects/{pid}/media", json={"path": str(mute), "sound_only": True})
    assert r.status_code == 415 and "no sound" in r.json()["detail"]
    m = api.post(f"/projects/{pid}/media", json={"path": str(write(tmp_path / "a.wav", melody(1)))}).json()
    assert m["kind"] == "audio"
    for bad in ({"hum": 55}, {"strength": 2}, {"format": "exe"}):
        assert api.post(f"/media/{m['id']}/sound/restore", json={"sound": bad}).status_code == 422
    j = api.post(f"/media/{m['id']}/sound/restore", json={"sound": OFF}).json()
    wait(api, j["id"], "done")


def test_a_format_windows_cannot_play_gets_a_copy(api, tmp_path):
    wav = write(tmp_path / "a.wav", melody(2))
    ogg = tmp_path / "a.ogg"
    subprocess.run([video.ffmpeg(), "-v", "error", "-i", str(wav), str(ogg)], check=True)
    for path, same in ((wav, True), (ogg, False)):
        _, m = add_photo(api, path)
        got = Path(api.post(f"/media/{m['id']}/listen").json()["path"])
        assert (got == path) == same and got.is_file()


def test_sound_of_a_video_is_restored_in_place(api, tmp_path):
    """The beep must stay at the same frame, also when a scene is cut out."""
    n, fps = 150, 25
    t = np.arange(n * RATE // fps) / RATE
    beep = 0.3 * np.sin(2 * np.pi * 700 * t) * ((t > 4.0) & (t < 4.2)) + np.random.default_rng(5).normal(size=len(t)) * 0.01
    wav = write(tmp_path / "s.wav", beep)
    src = make(tmp_path / "v.mp4", (picture(i, scene=i >= 60) for i in range(n)), sound=False,
               inputs=["-i", str(wav)], extra=["-c:a", "aac", "-b:a", "192k"])
    pid, media = add_photo(api, src)
    wait(api, api.get("/jobs").json()[0]["id"], "done")
    sound = {"noise": "gentle", "strength": 1.0, "normalize": False}
    body = {"export": {"audio": "restore"}, "sound": sound}
    assert api.post(f"/media/{media['id']}/estimate", json=body).status_code == 200
    job = wait(api, api.post(f"/media/{media['id']}/restore", json=body).json()["id"], "done", "failed")
    assert job["status"] == "done", job["error"]

    def start(path):
        x = np.abs(load(path)[0])
        return np.argmax(x > 0.1) / RATE, x[RATE:3 * RATE].mean() if len(x) > 4 * RATE else 0
    at, quiet = start(job["output_path"])
    assert abs(at - 4.0) < 0.03 and quiet < start(src)[1] * 0.3
    assert numbers(job["output_path"]) == list(range(n))

    first = api.get(f"/media/{media['id']}/video").json()["scenes"][0]
    api.put(f"/media/{media['id']}/scenes", json={"ids": [first["id"]], "excluded": True})
    job = wait(api, api.post(f"/media/{media['id']}/restore", json={**body, "only_selected": True}).json()["id"], "done", "failed")
    assert job["status"] == "done", job["error"]
    assert abs(start(job["output_path"])[0] - (4.0 - 60 / fps)) < 0.03

    # The same file can also be opened for its sound only.
    pid2 = api.post("/projects", json={"name": "s"}).json()["id"]
    m = api.post(f"/projects/{pid2}/media", json={"path": str(src), "sound_only": True}).json()
    assert m["kind"] == "audio"
    # Opened as a video later, it becomes one; the other way round it stays a video.
    assert api.post(f"/projects/{pid2}/media", json={"path": str(src)}).json()["kind"] == "video"
    assert api.post(f"/projects/{pid2}/media", json={"path": str(src), "sound_only": True}).json()["kind"] == "video"


def test_a_24_bit_result_has_an_exact_copy_to_listen_to(api, tmp_path):
    out, job = restored(api, write(tmp_path / "a.wav", melody(2)), **OFF, format="wav")
    copy = Path(api.post(f"/jobs/{job['id']}/listen").json()["path"])
    assert copy.suffix == ".flac" and np.abs(load(copy) - load(out)).max() < 1e-4
