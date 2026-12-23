"""Reading, measuring and writing sound through FFmpeg, in pieces."""
import re
import subprocess
import tempfile

import numpy as np

from ..core.errors import JobError
from ..video.media import FLAGS, ffmpeg, run_ffmpeg
from .spectrum import RATE

FORMATS = {"wav": ".wav", "flac": ".flac", "mp3": ".mp3", "m4a": ".m4a"}
KBPS = {"mp3": {"high": 320, "standard": 192, "small": 128}, "m4a": {"high": 256, "standard": 160, "small": 96}}
MAX_SECONDS = 12 * 3600
LAYOUT = {1: "mono", 2: "stereo"}


def probe(path):
    """Facts about the first sound in a file; also for videos."""
    p = subprocess.run([ffmpeg(), "-hide_banner", "-nostdin", "-i", str(path)], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", creationflags=FLAGS, timeout=60)
    text = p.stderr.split("At least one output file")[0]
    line = re.search(r"^  Stream #0:\d+.*?: Audio: (.*)$", text, re.M)
    length = re.search(r"Duration: (\d+):(\d+):([\d.]+)", text)
    if not line:
        raise JobError("This file has no sound the app can read.", "UNSUPPORTED_FILE")
    parts = line[1].split(", ")
    rate = re.search(r"(\d+) Hz", line[1])
    if not length or not rate:
        raise JobError("The length or format of this sound is unknown.", "UNSUPPORTED_FILE")
    count = {"mono": 1, "stereo": 2, "downmix": 2}.get(parts[2]) or int((re.match(r"(\d+) channels", parts[2]) or [0, 0])[1]) \
        or sum(int(n) for n in re.findall(r"\d", parts[2].split("(")[0])) or 2
    kbps = re.search(r"(\d+) kb/s", line[1])
    return {"audio": re.match(r"\w+", line[1])[0], "seconds": int(length[1]) * 3600 + int(length[2]) * 60 + float(length[3]),
            "sample_rate": int(rate[1]), "channels": count, "kbps": int(kbps[1]) if kbps else None}


def read(path, channels, filters=(), start=0.0, seconds=None, rate=RATE, block=RATE, log=None):
    """Yields blocks (channels, n) of float samples. Gaps in the file become silence, so the length stays right."""
    chain = ["aresample=async=1:first_pts=0" if not start else "aresample=async=1", *filters,
             f"aformat=sample_fmts=flt:sample_rates={rate}:channel_layouts={LAYOUT[channels]}"]
    cmd = [ffmpeg(), "-hide_banner", "-nostats", "-v", "info" if log is not None else "error", "-nostdin",
           *(["-ss", f"{start:.6f}"] if start else []), "-i", str(path), "-map", "0:a:0",
           *(["-t", f"{seconds:.6f}"] if seconds else []), "-af", ",".join(chain), "-f", "f32le", "-"]
    size = block * channels * 4
    with tempfile.TemporaryFile() as err:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=err, stdin=subprocess.DEVNULL, creationflags=FLAGS,
                             bufsize=1 << 20)
        got, ended = 0, False
        try:
            while data := p.stdout.read(size):
                data = data[:len(data) // (4 * channels) * 4 * channels]
                got += len(data)
                yield np.nan_to_num(np.frombuffer(data, np.float32)).reshape(-1, channels).T
            ended = True
        finally:
            p.stdout.close()
            if not ended:
                p.kill()
            p.wait()
        err.seek(0)
        text = err.read().decode("utf-8", "replace")
        if log is not None:
            log.append(text)
        if not got:
            raise JobError(f"No sound could be read. {text.strip()[-300:]}", "FILE_DAMAGED")


def loudness(text):
    """Loudness (LUFS) and highest peak (dB) from the summary FFmpeg prints; None for silence."""
    end = text[text.rfind("Summary:"):]
    level = re.search(r"I:\s+(-?[\d.]+) LUFS", end)
    peak = re.search(r"Peak:\s+(-?[\d.]+) dBFS", end)
    level = float(level[1]) if level else -70.0
    return (level if level > -69 else None), (float(peak[1]) if peak else None)


def encode(raw, channels, target, form, quality, rate, filters, source=None):
    """Writes 48 kHz float samples from a file as a finished sound file. Titles of the original are kept."""
    coding = {"wav": ["-c:a", "pcm_s16le" if quality == "standard" else "pcm_s24le", "-f", "wav"],
              "flac": ["-c:a", "flac", "-sample_fmt", "s16" if quality == "standard" else "s32", "-f", "flac"],
              "mp3": ["-c:a", "libmp3lame", "-b:a", f"{KBPS['mp3'][quality]}k", "-f", "mp3"] if form == "mp3" else [],
              "m4a": ["-c:a", "aac", "-b:a", f"{KBPS['m4a'][quality]}k", "-movflags", "+faststart", "-f", "ipod"] if form == "m4a" else []}[form]
    run_ffmpeg(["-f", "f32le", "-ar", RATE, "-ac", channels, "-i", raw, *(["-i", source, "-map_metadata", 1] if source else []),
                "-map", "0:a:0", "-af", ",".join(filters) or "anull", "-ar", rate, *coding, target])


def overview(path, info, points=1200, analyse=True):
    """The shape of the sound for drawing and, with analyse, its loudness and mains hum. One pass, little memory."""
    rate, log = 8000, []
    bucket = max(1, round(info["seconds"] * rate / points))
    peaks, rest, low, slow = [], np.zeros(0, np.float32), [], []
    step = max(1, int(info["seconds"] / 2 // 150))  # at most about 150 pieces of 2 s are looked at for hum
    for n, x in enumerate(read(path, 1, ["ebur128=peak=sample"] if analyse else [], rate=rate, block=2 * rate, log=log if analyse else None)):
        if analyse and n % step == 0 and x.shape[1] == 2 * rate:
            low.append(np.abs(np.fft.rfft(x[0] * np.hanning(2 * rate)))[:1000] ** 2)  # 0 to 500 Hz, in steps of 0.5 Hz
        x = np.concatenate([rest, np.abs(x[0])])
        k = len(x) // bucket
        if k:
            peaks.append(x[:k * bucket].reshape(k, bucket).max(1))
        rest = x[k * bucket:]
    if len(rest):
        peaks.append(rest.max(keepdims=True))
    peaks = np.concatenate(peaks)
    out = {"peaks": [round(float(p), 3) for p in peaks.clip(0, 1)]}
    if analyse:
        out["lufs"], out["peak_db"] = loudness(log[0])
        out["hum"], out["hum_lines"] = find_hum(np.array(low))
    return out


def find_hum(power):
    """(50 or 60, the multiples that stand out) when mains hum is there all the time, else (None, []).

    power: pieces x steps of 0.5 Hz.
    """
    best, score = (None, []), 0
    if len(power) < 2:
        return best
    steady = np.percentile(power, 20, axis=0) + 1e-9
    for base in (50, 60):
        over = {}
        for k in range(1, 9):
            at = 2 * base * k
            around = np.r_[steady[at - 24:at - 6], steady[at + 7:at + 25]]
            db = 10 * np.log10(steady[at - 1:at + 2].max() / np.median(around))
            if db > 12:
                over[k] = db
        if len(over) >= 2 and sum(over.values()) > score:
            best, score = (base, list(over)), sum(over.values())
    return best
