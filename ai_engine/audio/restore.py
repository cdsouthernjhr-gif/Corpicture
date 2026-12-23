"""Cleans a recording: clicks, hum, noise and hiss, then clarity and loudness. The original is only read."""
import os
import shutil
import subprocess
from pathlib import Path

import numpy as np

from . import media
from .spectrum import BINS, HOP, RATE, Analysis, Synthesis
from .speech import MODEL, Speech
from ..core.errors import JobError
from ..core.imaging import free_name

BLOCK = HOP * 300  # 3 seconds
TARGET = -16.0  # LUFS, usual for speech and music on a PC or phone
CEILING = 0.891  # -1 dB, so that compressed formats do not clip
PREVIEW = 15  # seconds
FREQ = np.arange(BINS) * RATE / (2 * (BINS - 1))


def models(params):
    p = params["sound"]
    return [MODEL] if p["noise"] == "speech" and p["strength"] > 0 else []


def ram_bytes(_w, _h, params):
    return (550 if models(params) else 300) * 1024**2


def channels_of(info):
    return min(2, info["channels"])


def temp_bytes(params):
    info = params["info"]
    return int((info["seconds"] + 5) * RATE * channels_of(info) * 4) + 20 * 1024**2


def before_filters(p):
    """Repairs that FFmpeg does on the samples."""
    out = []
    if p["clicks"]:
        out.append("adeclick=window=55:overlap=75:threshold=3")
    if p["hum"]:  # narrow, and only where there is hum: voices have tones there too
        out += [f"bandreject=f={p['hum'] * k}:width_type=h:w=1" for k in p.get("hum_lines") or range(1, 7)]
    return out


def after_filters(p):
    c = p["clarity"]
    if not c:
        return []
    return ["highpass=f=70", f"equalizer=f=250:width_type=o:w=1.4:g={-3 * c:.2f}",
            f"equalizer=f=3400:width_type=o:w=1.6:g={6 * c:.2f}",
            f"acompressor=threshold=0.08:ratio={1 + 1.5 * c:.2f}:attack=8:release=160:makeup=1"]


class Noise:
    """Noise that is there all the time: measured in the quiet moments of the recording, then turned down.

    Works for music too. Voices and instruments stay, because only what is as weak as the noise gets quieter.
    """

    def __init__(self, profile, depth):
        self.noise, self.floor = profile, 10 ** (-depth / 20)
        self.last = np.zeros_like(profile)

    @staticmethod
    def depth(p):
        """How many dB each frequency may be turned down."""
        every = 24 * p["strength"] if p["noise"] == "gentle" else 0
        hiss = 24 * p["hiss"] * np.clip((FREQ - 2500) / 1500, 0, 1)
        return np.maximum(every, hiss)

    def __call__(self, spec):
        out = np.empty_like(spec)
        power = np.abs(spec) ** 2
        for i in range(spec.shape[1]):
            over = power[:, i] / self.noise
            # Mostly the last frame's answer: without it, the noise turns into short random tones.
            ratio = 0.97 * self.last + 0.03 * np.maximum(over - 1, 0)
            gain = ratio / (1 + ratio)
            self.last = gain**2 * over
            out[:, i] = spec[:, i] * np.maximum(gain, self.floor)
        return out


def noise_profile(source, info, filters, check):
    """Power of the noise per channel and frequency, from at most two minutes spread over the recording."""
    n, length = channels_of(info), info["seconds"]
    starts = [0.0] if length <= 120 else [i * (length - 10) / 11 for i in range(12)]
    pieces = []
    for at in starts:
        a = Analysis(n)
        for x in media.read(source, n, filters, at, None if length <= 120 else 10, block=BLOCK):
            x = x[:, :x.shape[1] // HOP * HOP]
            if not x.shape[1]:
                continue
            power = np.abs(a(x)) ** 2
            k = power.shape[1] // 8 * 8
            pieces.append(power[:, :k].reshape(n, -1, 8, BINS).mean(2))
            check()
    power = np.concatenate(pieces, 1)
    loud = power.sum((0, 2)) > 1e-11  # digital silence says nothing about the noise
    if not loud.any():
        return np.full((n, BINS), 1e-12, np.float32)
    # The quiet tenth, corrected for how much an average of 8 frames scatters.
    return np.percentile(power[:, loud], 10, axis=1).astype(np.float32) * 1.6 + 1e-13


def clean(session, source, info, p, raw, progress, check, start=0.0, seconds=None):
    """Writes the cleaned samples to a file and returns their number per channel."""
    n, filters = channels_of(info), before_filters(p)
    depth = Noise.depth(p)
    noise = Noise(noise_profile(source, info, filters, check), depth) if depth.any() else None
    speech = [Speech(session, p["strength"]) for _ in range(n)] if session else []
    a, b, got, given = Analysis(n), Synthesis(n), 0, -HOP
    end = np.zeros((n, 0), np.float32)

    def write(spec, f, limit=None):
        nonlocal given
        if not spec.shape[1]:
            return
        x = b(spec)
        if given < 0:
            x, given = x[:, HOP:], 0
        if limit is not None:
            x = x[:, :max(0, limit - given)]
        given += x.shape[1]
        f.write(x.T.astype("<f4").tobytes())

    def through(x, f, last=False):
        spec = a(x) if x.shape[1] else np.zeros((n, 0, BINS), np.complex64)
        if noise and spec.shape[1]:
            spec = noise(spec)
        if speech:
            spec = np.stack([s(c, last) for s, c in zip(speech, spec)])
        write(spec, f, got if last else None)

    with open(raw, "wb") as f:
        for x in media.read(source, n, filters, start, seconds, block=BLOCK):
            got += x.shape[1]
            x = np.concatenate([end, x], 1)
            k = x.shape[1] // HOP * HOP
            end = x[:, k:]
            if k:
                through(x[:, :k], f)
            check()
            progress(got)
        through(np.pad(end, ((0, 0), (0, 2 * HOP - end.shape[1]))), f, last=True)
    if given != got:
        raise JobError(f"The cleaned sound has {given} samples instead of {got}.", "OUTPUT_INVALID")
    return got


def finish_filters(p, raw, n, info=None):
    """Clarity, loudness and volume. The limiter only touches peaks that would clip."""
    chain, gain = after_filters(p), p["volume"]
    if p["normalize"]:
        level = info.get("lufs") if info else None
        if level is None:
            level = media.loudness(_measure(raw, n, [*chain, "ebur128"]))[0]
        if level is not None:
            gain += float(np.clip(TARGET - level, -40, 40))
    return [*chain, f"volume={gain:.2f}dB", f"alimiter=limit={CEILING}:attack=5:release=60:level=false:latency=true"]


def _measure(raw, n, filters):
    p = subprocess.run([media.ffmpeg(), "-hide_banner", "-nostats", "-nostdin", "-f", "f32le", "-ar", str(RATE), "-ac", str(n),
                        "-i", str(raw), "-af", ",".join(filters), "-f", "null", "-"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", creationflags=media.FLAGS)
    if p.returncode:
        raise JobError(f"FFmpeg failed: {p.stderr.strip()[-400:]}", "FFMPEG_FAILED")
    return p.stderr


def make(sessions, source, info, p, target, folder, progress, check, metadata=True):
    """The whole recording as a finished file. progress: called with a part from 0 to 1."""
    raw, n = Path(folder) / "clean.f32", channels_of(info)
    total = max(1, info["seconds"] * RATE)
    try:
        count = clean(sessions.get(MODEL), source, info, p, raw, lambda d: progress(min(d / total, 1) * 0.9), check)
        filters = finish_filters(p, raw, n)
        progress(0.95)
        rate = 44100 if info["sample_rate"] % 11025 == 0 else 48000
        media.encode(raw, n, target, p["format"], p["quality"], rate, filters, source if metadata else None)
        written = media.probe(target)["seconds"]
        if abs(written - count / RATE) > 0.15:
            raise JobError(f"The finished sound is {written:.1f} s long instead of {count / RATE:.1f} s. It was not saved.",
                           "OUTPUT_INVALID")
        progress(1)
    finally:
        raw.unlink(missing_ok=True)


def unchanged(source, stamp):
    st = Path(source).stat()
    if [st.st_size, st.st_mtime_ns] != stamp:
        raise JobError("The file has changed since this job was created. Start a new job.", "FILE_CHANGED")


def run(sessions, job, progress, check):
    p, source = job["params"], Path(job["source"])
    unchanged(source, p["stamp"])
    out_dir = Path(job["out_dir"])
    out_dir.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(out_dir).free < 200 * 1024**2:
        raise JobError("There is not enough disk space for the result.", "INSUFFICIENT_STORAGE")
    side = out_dir / f".job-{job['id']}.part"
    progress(0, 1000)
    try:
        make(sessions, source, p["info"], p["sound"], side, job["temp"], lambda d: progress(round(d * 1000), 1000), check)
        final = free_name(out_dir, f"{source.stem}_restored", media.FORMATS[p["sound"]["format"]])
        os.replace(side, final)
    finally:
        side.unlink(missing_ok=True)
    return final


def preview(sessions, job, progress, check):
    """A short piece, cleaned like the whole recording, next to the same piece of the original."""
    p, folder, source = job["params"], Path(job["params"]["folder"]), job["source"]
    info, sound, n = p["info"], p["sound"], channels_of(p["info"])
    unchanged(source, p["stamp"])
    start = max(0.0, min(p["start"], info["seconds"] - PREVIEW))
    raw = Path(job["temp"]) / "clean.f32"
    folder.mkdir(parents=True, exist_ok=True)
    progress(0, 1000)
    clean(sessions.get(MODEL), source, info, sound, raw, lambda d: progress(min(900, round(d / RATE / PREVIEW * 900)), 1000),
          check, start, PREVIEW)
    # The loudness of the whole recording, so that a quiet moment stays as quiet as it will be in the result.
    after, before = folder / f"preview-{job['id']}.wav", folder / f"preview-{job['id']}-before.wav"
    media.encode(raw, n, after, "wav", "standard", RATE, finish_filters(sound, raw, n, info))
    media.run_ffmpeg([*(["-ss", f"{start:.6f}"] if start else []), "-i", source, "-map", "0:a:0", "-t", PREVIEW, "-ac", n, "-ar", RATE,
                      "-c:a", "pcm_s16le", before])
    for old in folder.glob("preview-*.wav"):
        if old not in (after, before):
            old.unlink(missing_ok=True)
    progress(1000, 1000)
    return after
