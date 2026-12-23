"""Reading and writing video through FFmpeg, one frame at a time.

Every video is read on a fixed grid: frame n is what a viewer sees at n / fps seconds. That gives each
frame one number, also for variable-rate and slightly broken files, and keeps picture and sound together.
"""
import functools
import os
import re
import subprocess
import tempfile
from fractions import Fraction
from pathlib import Path

import numpy as np

from ..core.errors import JobError

FLAGS = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
LEAD = 3  # seconds decoded before the wanted frame, for files with imprecise seeking


@functools.cache
def ffmpeg():
    import imageio_ffmpeg
    return imageio_ffmpeg.get_ffmpeg_exe()


def _rate(text):
    value = float(text.replace("k", "")) * (1000 if "k" in text else 1)
    for f in [Fraction(n * 1000, 1001) for n in (24, 30, 48, 60, 120)] + [Fraction(n) for n in range(1, 241)]:
        if abs(float(f) - value) / value < 0.0008:  # FFmpeg prints two decimals
            return f
    return Fraction(value).limit_denominator(1000)


def probe(path):
    """Facts about a video; sizes are as shown on screen (upright, square pixels)."""
    p = subprocess.run([ffmpeg(), "-hide_banner", "-nostdin", "-i", str(path)], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", creationflags=FLAGS, timeout=60)
    text = p.stderr.split("At least one output file")[0]
    streams = re.findall(r"^  Stream #0:\d+.*?(?=^  Stream #|^  Chapter|\Z)", text, re.S | re.M)
    video = next((s for s in streams if ": Video:" in s and "attached pic" not in s), None)
    length = re.search(r"Duration: (\d+):(\d+):([\d.]+)(?:, start: (-?[\d.]+))?", text)
    if not video or not length:
        raise JobError("This is not a video the app can read.", "UNSUPPORTED_FILE")
    line = video.split("\n")[0]
    size = re.search(r", (\d{2,5})x(\d{2,5})", line)
    fps = re.search(r"([\d.]+k?) fps", line)
    tbr = re.search(r"([\d.]+k?) tbr", line)
    if not size or not (fps or tbr):
        raise JobError("The size or frame rate of this video is unknown.", "UNSUPPORTED_FILE")
    rate = _rate((fps or tbr)[1])
    if tbr and fps and abs(float(_rate(tbr[1])) / float(rate) - 1) < 0.05:
        rate = _rate(tbr[1])  # the average of a variable-rate file is a little below its real rate
    if not 1 <= rate <= 240:
        raise JobError(f"The frame rate of this video ({float(rate):g}) is not supported.", "UNSUPPORTED_FILE")
    w, h = int(size[1]), int(size[2])
    sar = re.search(r"SAR (\d+):(\d+)", line)
    if sar and int(sar[1]) and int(sar[2]):
        w = round(w * int(sar[1]) / int(sar[2]))
    turn = re.search(r"rotation of (-?[\d.]+)", video)
    if turn and round(abs(float(turn[1]))) % 180 == 90:
        w, h = h, w
    audio = next((s for s in streams if ": Audio:" in s), None)
    seconds = int(length[1]) * 3600 + int(length[2]) * 60 + float(length[3])
    return {"width": w, "height": h, "fps": str(rate), "duration": seconds, "start": float(length[4] or 0),
            "frames": max(1, round(seconds * rate)), "interlaced": bool(re.search(r"(top|bottom) first", line)),
            "matrix": "bt709" if "bt709" in line or ("bt470" not in line and "smpte170m" not in line and h >= 720)
            else "bt601",
            "codec": re.search(r"Video: (\w+)", line)[1], "hdr": "smpte2084" in line or "arib-std-b67" in line,
            "audio": re.search(r"Audio: (\w+)", audio)[1] if audio else None}


def read(path, info, start, count, size=None, filters=(), step=1, preroll=0):
    """Yields up to `count` RGB frames from grid frame `start`. Memory use is one frame."""
    fps = Fraction(info["fps"])
    w, h = size or (info["width"], info["height"])
    first = start - preroll
    begin = float(first / fps)
    seek = max(0.0, begin - LEAD) if info.get("seek", True) else 0  # see scenes.run
    chain = (["bwdif=mode=send_frame:deint=all"] if info["interlaced"] else [])
    chain += [f"fps=fps={fps}:start_time={info['start'] + begin:.6f}", *filters]
    if preroll:
        chain.append(f"trim=start_frame={preroll}")
    if step > 1:
        chain.append(f"select=not(mod(n\\,{step}))")
    chain += [f"scale={w}:{h}:flags=bicubic+accurate_rnd+full_chroma_int:in_color_matrix={info['matrix']}", "format=rgb24"]
    cmd = [ffmpeg(), "-v", "error", "-nostdin", "-copyts", *(["-ss", f"{seek:.6f}"] if seek else []), "-i", str(path),
           "-map", "0:v:0", "-vf", ",".join(chain), "-frames:v", str(count), "-fps_mode", "passthrough",
           "-f", "rawvideo", "-"]
    with tempfile.TemporaryFile() as err:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=err, stdin=subprocess.DEVNULL,
                             creationflags=FLAGS, bufsize=1 << 20)
        got = 0
        try:
            while got < count:
                data = p.stdout.read(w * h * 3)
                if len(data) < w * h * 3:
                    break
                got += 1
                yield np.frombuffer(data, np.uint8).reshape(h, w, 3)
            if not got and count:
                err.seek(0)
                detail = err.read().decode("utf-8", "replace").strip()[-300:]
                raise JobError(f"No picture could be read at {begin:.1f} s. {detail}", "FILE_DAMAGED")
        finally:
            p.stdout.close()
            p.kill()
            p.wait()


class Writer:
    """Encodes frames to one H.264 part. Parts have the same settings, so they join without re-encoding."""

    def __init__(self, path, size, out_size, fps, filters=(), export=None):
        self.path, fps = Path(path), Fraction(fps)
        w, h = size
        chain = [f"scale={out_size[0]}:{out_size[1]}:flags=lanczos+accurate_rnd:out_color_matrix=bt709:out_range=tv",
                 *filters, "format=yuv420p"]
        self.err = tempfile.TemporaryFile()
        coding = encoder(export or {})
        self.p = subprocess.Popen(
            [ffmpeg(), "-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{w}x{h}",
             "-r", str(fps), "-i", "-", "-vf", ",".join(chain), *coding, "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
             "-color_range", "tv", "-video_track_timescale", str(timescale(fps)), "-f", "mp4", str(self.path)],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=self.err, creationflags=FLAGS)

    def write(self, frame):
        try:
            self.p.stdin.write(np.ascontiguousarray(frame).data)
        except OSError:
            self._fail()

    def _fail(self):
        self.p.kill()
        self.p.wait()
        self.err.seek(0)
        raise JobError("The video could not be written: " + self.err.read().decode("utf-8", "replace").strip()[-300:], "FFMPEG_FAILED")

    def close(self):
        try:
            self.p.stdin.close()
        except OSError:
            self._fail()
        if self.p.wait():
            self._fail()
        self.err.close()

    def abort(self):
        self.p.kill()
        self.p.wait()
        self.err.close()


CRF = {"libx264": {"high": 17, "standard": 21, "small": 26}, "libx265": {"high": 20, "standard": 24, "small": 29}}


def encoder(export):
    """Encoder settings. No B-frames, so that parts join without a gap."""
    h265 = export.get("codec") == "h265"
    name = "libx265" if h265 else "libx264"
    out = ["-c:v", name, "-preset", "veryfast", "-bf", "0"]
    if h265:
        out += ["-x265-params", "bframes=0:log-level=error", "-tag:v", "hvc1"]  # hvc1: Apple and Windows players need it
    kbps = export.get("bitrate_kbps")
    if kbps:
        return out + ["-b:v", f"{kbps}k", "-maxrate", f"{kbps * 3 // 2}k", "-bufsize", f"{kbps * 2}k"]
    return out + ["-crf", str(CRF[name][export.get("quality") or "high"])]


def timescale(fps):
    fps = Fraction(fps)
    return fps.numerator * (1 if fps.numerator >= 1000 else 1000)


def run_ffmpeg(args):
    p = subprocess.run([ffmpeg(), "-v", "error", "-nostdin", "-y", *map(str, args)], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", creationflags=FLAGS)
    if p.returncode:
        raise JobError(f"FFmpeg failed: {p.stderr.strip()[-400:]}", "FFMPEG_FAILED")


def count_frames(path):
    p = subprocess.run([ffmpeg(), "-hide_banner", "-nostdin", "-i", str(path), "-map", "0:v:0", "-c", "copy", "-f",
                        "null", "-"], capture_output=True, text=True, encoding="utf-8", errors="replace",
                       creationflags=FLAGS)
    found = re.findall(r"frame=\s*(\d+)", p.stderr)
    return int(found[-1]) if found else 0


def join(parts, source, info, spans, target, folder, h265=False):
    """Joins the parts and adds the sound. spans: the source seconds shown, or None for the whole video."""
    listing = Path(folder) / "parts.txt"
    listing.write_text("".join(f"file '{Path(p).name}'\n" for p in parts), encoding="utf-8")
    cmd = ["-f", "concat", "-safe", "0", "-i", listing]
    if info["audio"]:
        cmd += ["-i", source]
        if spans is None:
            copy = info["audio"] in ("aac", "mp3", "ac3")
            cmd += ["-map", "0:v:0", "-map", "1:a:0", *(["-c:a", "copy"] if copy else ["-c:a", "aac", "-b:a", "192k"])]
        else:
            # Fill gaps first, so that every scene keeps exactly its own length of sound.
            chain = [f"[1:a:0]aresample=async=1:first_pts=0,asplit={len(spans)}" + "".join(f"[a{i}]" for i in range(len(spans)))]
            for i, (a, b) in enumerate(spans):
                chain.append(f"[a{i}]atrim={a:.6f}:{b:.6f},asetpts=PTS-STARTPTS,apad=whole_dur={b - a:.6f}[b{i}]")
            chain.append("".join(f"[b{i}]" for i in range(len(spans))) + f"concat=n={len(spans)}:v=0:a=1[out]")
            script = Path(folder) / "sound.txt"  # a file, because Windows limits the length of a command
            script.write_text(";\n".join(chain), encoding="utf-8")
            cmd += ["-/filter_complex", script, "-map", "0:v:0", "-map", "[out]", "-c:a", "aac", "-b:a", "192k"]
    else:
        cmd += ["-map", "0:v:0"]
    run_ffmpeg([*cmd, "-c:v", "copy", *(["-tag:v", "hvc1"] if h265 else []), "-movflags", "+faststart", "-f", "mp4", target])
